package hxc.parser;

import hxc.ast.Ast;
import hxc.ast.Ast.Token;
import hxc.ast.Ast.Constant;
import hxc.ast.Ast.StringLiteralKind;
import hxc.ast.Position;
import hxc.ast.Ast.InvalidEscapeSequence;

class Lexer {
	// Identifiers are the largest live String population in a compile: the same few thousand
	// names repeat across every module, and each duplicate SURVIVES inside the AST. hxcpp
	// charges a survivor about 183 bytes once the heap is fragmented, because Immix charges a
	// 128-byte row whole when any live object touches it, so the duplicates are not paid for
	// by their content but by the rows they scatter across. Pooling leaves one object per
	// distinct name; the probe string built to look the pool up dies in the young generation,
	// where allocation is nearly free. Sharing is invisible to the language (String compares
	// by value, and nothing in hxc keys an ObjectMap by String).
	//
	// Deliberately static and never cleared: the pool is bounded by the number of distinct
	// identifiers, and a compilation server wants the sharing to persist across requests.
	static var identPool:haxe.ds.StringMap<String> = new haxe.ds.StringMap();

	static inline function intern(s:String):String {
		var hit = identPool.get(s);
		if (hit != null) return hit;
		identPool.set(s, s);
		return s;
	}

	final src:String;
	final file:String;
	var pos:Int;
	final len:Int;

	// See Position.utf8FirstInvalid. -1 when the source is clean, which is the overwhelming case
	// and costs one comparison per token.
	final malformedAt:Int;

	public function new(src:String, file:String) {
		this.src = src;
		this.file = file;
		this.pos = 0;
		this.len = src.length;
		this.malformedAt = Position.malformedAt(file);
		skipHeader();
	}

	/** Current byte offset of the lexer cursor. */
	public inline function offset():Int
		return pos;

	/** Position of the cursor itself, for the Eof sentinel a deferred fault leaves behind. */
	public function curPos():Position
		return mkPos(pos, pos);

	// Source positions count UNICODE CODE POINTS, while a Haxe string indexes UTF-16 code units, so an
	// astral character counts twice here; without conversion every position after it is one too far right.
	// Convert at the single construction point; a source with no astral character (the overwhelming
	// majority) resolves to the identity after one scan.
	var hiSurrogates:Null<Array<Int>> = null;

	function scanSurrogates():Array<Int> {
		var a:Array<Int> = [];
		var i = 0;
		while (i < len) {
			var c = StringTools.fastCodeAt(src, i);
			if (c >= 0xD800 && c <= 0xDBFF) a.push(i);
			i++;
		}
		hiSurrogates = a;
		return a;
	}

	function codePointOffset(i:Int):Int {
		var a = hiSurrogates != null ? hiSurrogates : scanSurrogates();
		if (a.length == 0) return i;
		var lo = 0;
		var hi = a.length;
		while (lo < hi) {
			var mid = (lo + hi) >> 1;
			if (a[mid] < i) lo = mid + 1 else hi = mid;
		}
		return i - lo;
	}

	inline function mkPos(pmin:Int, pmax:Int):Position
		return new Position(file, codePointOffset(pmin), codePointOffset(pmax));

	inline function peek(o:Int = 0):Int {
		var i = pos + o;
		// A malformed UTF-8 sequence is an error as soon as any read touches it: mid-string, mid-comment,
		// and on the one-unit lookahead the DFA takes past a finished token. A clean file (malformedAt ==
		// -1, the overwhelming case) pays one predictable comparison. Reported at the start of the file.
		if (malformedAt >= 0 && i >= malformedAt)
			throw new LexerError(MalformedFile, new Position(file, 0, 0));
		return i < len ? src.charCodeAt(i) : -1;
	}

	inline function text(start:Int):String
		return src.substr(start, pos - start);

	// StringBuf.addChar mangles a lone surrogate half on hxcpp (it becomes U+FFFD),
	// so an astral char must be copied as one code point for the literal to
	// round-trip the source exactly.
	function copyChar(buf:StringBuf):Void {
		var c = peek();
		if (c >= 0xD800 && c <= 0xDBFF) {
			var n = peek(1);
			if (n >= 0xDC00 && n <= 0xDFFF) {
				buf.addChar(0x10000 + ((c - 0xD800) << 10) + (n - 0xDC00));
				pos += 2;
				return;
			}
		}
		buf.addChar(c);
		pos++;
	}

	function mk(start:Int, t:Token):TokenInfo {
		var ti = new TokenInfo(t, mkPos(start, pos));
		ti.rawPmin = start;
		return ti;
	}

	/**
	 * Scan a markup literal from the raw offset of a `<` the parser has decided is markup, exactly as
	 * the pre-pass would have. An unterminated scan raises the lexer's own error at the `<`. `start`
	 * is the
	 * `<` alone (the span the metadata entry gets), `end` the whole literal.
	 */
	public function scanMarkupAt(raw:Int):{xml:String, start:Position, end:Position} {
		pos = raw;
		if (peek() != "<".code) throw new haxe.Exception("scanMarkupAt: not at `<`");
		var xml = lexXml();
		return {xml: xml, start: mkPos(raw, raw + 1), end: mkPos(raw, pos)};
	}

	static inline function isDigit(c:Int):Bool
		return c >= "0".code && c <= "9".code;

	static inline function isHex(c:Int):Bool
		return isDigit(c) || (c >= "a".code && c <= "f".code) || (c >= "A".code && c <= "F".code);

	static inline function isLower(c:Int):Bool
		return c >= "a".code && c <= "z".code;

	static inline function isUpper(c:Int):Bool
		return c >= "A".code && c <= "Z".code;

	static inline function isAlpha(c:Int):Bool
		return isLower(c) || isUpper(c);

	static inline function isIdentChar(c:Int):Bool
		return isAlpha(c) || isDigit(c) || c == "_".code;

	static function isXmlNameStart(c:Int):Bool {
		return c == "$".code || c == ":".code || c == "_".code || (c >= "A".code && c <= "Z".code) || (c >= "a".code && c <= "z".code)
			|| (c >= 0xC0 && c <= 0xD6) || (c >= 0xD8 && c <= 0xF6) || (c >= 0xF8 && c <= 0x2FF) || (c >= 0x370 && c <= 0x37D)
			|| (c >= 0x37F && c <= 0x1FFF) || (c >= 0x200C && c <= 0x200D) || (c >= 0x2070 && c <= 0x218F) || (c >= 0x2C00 && c <= 0x2FEF)
			|| (c >= 0x3001 && c <= 0xD7FF) || (c >= 0xF900 && c <= 0xFDCF) || (c >= 0xFDF0 && c <= 0xFFFD) || (c >= 0x10000 && c <= 0xEFFFF);
	}

	static function isXmlNameChar(c:Int):Bool {
		return isXmlNameStart(c) || c == "-".code || c == ".".code || isDigit(c) || c == 0xB7 || (c >= 0x300 && c <= 0x36F)
			|| (c >= 0x203F && c <= 0x2040);
	}

	// Recursive over 0xfeff and the "#!" line; the trailing newline
	// matches the zero-width "" arm and is left for token. Loop to mirror the recursion (any number
	// of leading BOMs, then one shebang line).
	function skipHeader():Void {
		while (true) {
			if (peek() == 0xFEFF) {
				pos++;
				continue;
			}
			// A UTF-8 BOM read as bytes is the three-byte sequence EF BB BF.
			if (peek() == 0xEF && peek(1) == 0xBB && peek(2) == 0xBF) {
				pos += 3;
				continue;
			}
			if (peek() == "#".code && peek(1) == "!".code) {
				while (pos < len && peek() != "\n".code && peek() != "\r".code)
					pos++;
				continue;
			}
			break;
		}
	}

	/** Token. Returns the next token, including Comment/CommentLine. */
	public function token():TokenInfo {
		while (true) {
			var c = peek();
			if (c == " ".code || c == "\t".code || c == "\n".code || c == "\r".code)
				pos++;
			else
				break;
		}
		var start = pos;
		var c = peek();
		if (c == -1)
			return mk(start, Eof);

		if (isDigit(c))
			return number(start);
		if (c == ".".code && isDigit(peek(1)))
			return numberDotStart(start);

		// "//" comment and "/*", handled in symbol via '/'
		if (c == "/".code && peek(1) == "*".code)
			return readBlockComment(start);
		if (c == "/".code && peek(1) == "/".code)
			return readLineComment(start);

		if (c == '"'.code)
			return readDoubleString(start);
		if (c == "'".code)
			return readSingleString(start);

		if (c == "~".code && peek(1) == "/".code)
			return readRegexp(start);

		// '#', ident, ident starts lowercase or '_' (never uppercase); `#Foo` is not
		// a sharp token (it falls to symbol -> Invalid_character on '#').
		if (c == "#".code && (isLower(peek(1)) || peek(1) == "_".code))
			return sharp(start);

		if (c == "$".code)
			return dollar(start);

		if (isLower(c) || c == "_".code)
			return identOrKeyword(start);
		if (isUpper(c))
			return upperIdent(start);

		return symbol(start);
	}

	function number(start:Int):TokenInfo {
		// Else `0x`/`0X`/`0xg` fall back to standalone `0` + ident, per sedlex maximal-munch.
		if (peek() == "0".code && peek(1) == "x".code && isHex(peek(2))) {
			pos += 2;
			while (isHex(peek()) || (peek() == "_".code && isHex(peek(1))))
				pos++;
			consumeIntSuffix();
			return mk(start, splitIntSuffix(text(start)));
		}
		if (peek() == "0".code)
			pos++; // Standalone "0"
		else {
			pos++;
			consumeSepDigits();
		}
		// Integer "..." -> IntInterval
		if (peek() == ".".code && peek(1) == ".".code && peek(2) == ".".code) {
			var s = text(start);
			pos += 3;
			return mk(start, IntInterval(s));
		}
		if (peek() == ".".code && (isDigit(peek(1)) || (isExpChar(peek(1)) && expDigitsAt(2)))) {
			pos++;
			consumeIntegerDigits();
			if (hasExponentAhead())
				consumeExponent();
			consumeFloatSuffix();
			return mk(start, splitFloatSuffix(text(start)));
		}
		if (hasExponentAhead()) {
			consumeExponent();
			consumeFloatSuffix();
			return mk(start, splitFloatSuffix(text(start)));
		}
		if (hasFloatSuffixAhead()) {
			consumeFloatSuffix();
			return mk(start, splitFloatSuffix(text(start)));
		}
		consumeIntSuffix();
		return mk(start, splitIntSuffix(text(start)));
	}

	function numberDotStart(start:Int):TokenInfo {
		pos++;
		consumeIntegerDigits();
		if (hasExponentAhead())
			consumeExponent();
		consumeFloatSuffix();
		return mk(start, splitFloatSuffix(text(start)));
	}

	static inline function isExpChar(c:Int):Bool
		return c == "e".code || c == "E".code;

	// A valid exponent digit run begins at offset o: a digit, or a sign then a digit
	inline function expDigitsAt(o:Int):Bool
		return isDigit(peek(o)) || ((peek(o) == "+".code || peek(o) == "-".code) && isDigit(peek(o + 1)));

	inline function hasExponentAhead():Bool
		return isExpChar(peek()) && expDigitsAt(1);

	inline function consumeIntegerDigits():Void {
		while (isDigit(peek()) || (peek() == "_".code && isDigit(peek(1))))
			pos++;
	}

	inline function consumeSepDigits():Void {
		while (isDigit(peek()) || (peek() == "_".code && isDigit(peek(1))))
			pos++;
	}

	function consumeExponent():Void {
		pos++;
		if (peek() == "+".code || peek() == "-".code)
			pos++;
		consumeIntegerDigits();
	}

	function hasFloatSuffixAhead():Bool {
		var p = pos;
		if (peek() == "_".code)
			p++;
		return p < len && src.charCodeAt(p) == "f".code && p + 1 < len && isDigit(src.charCodeAt(p + 1));
	}

	function consumeFloatSuffix():Void {
		if (hasFloatSuffixAhead()) {
			if (peek() == "_".code)
				pos++;
			pos++;
			consumeSepDigits();
		}
	}

	function consumeIntSuffix():Void {
		var p = pos;
		if (peek() == "_".code)
			p++;
		if (p < len && (src.charCodeAt(p) == "i".code || src.charCodeAt(p) == "u".code) && p + 1 < len && isDigit(src.charCodeAt(p + 1))) {
			pos = p + 1;
			consumeSepDigits();
		}
	}

	static function splitSuffix(s:String, isInt:Bool):{lit:String, suffix:Null<String>} {
		var n = s.length;
		var pivot = -1;
		for (i in 0...n) {
			var c = s.charCodeAt(i);
			if (c == "i".code || c == "u".code)
				pivot = i;
			else if (c == "f".code && !isInt)
				pivot = i;
		}
		if (pivot < 0)
			return {lit: s, suffix: null};
		var litLen = s.charCodeAt(pivot - 1) == "_".code ? pivot - 1 : pivot;
		return {lit: s.substr(0, litLen), suffix: s.substr(pivot)};
	}

	static function splitIntSuffix(s:String):Token {
		var r = splitSuffix(s, true);
		return Const(CInt(r.lit, r.suffix));
	}

	static function splitFloatSuffix(s:String):Token {
		var r = splitSuffix(s, false);
		return Const(CFloat(r.lit, r.suffix));
	}

	function identOrKeyword(start:Int):TokenInfo {
		while (isIdentChar(peek()))
			pos++;
		var s = text(start);
		var kw = Keywords.lookup(s);
		return kw != null ? mk(start, Kwd(kw)) : mk(start, Const(CIdent(intern(s))));
	}

	function upperIdent(start:Int):TokenInfo {
		while (isIdentChar(peek()))
			pos++;
		return mk(start, Const(CIdent(intern(text(start)))));
	}

	// '"' -> string (raw) -> unescape
	function readDoubleString(start:Int):TokenInfo {
		pos++; // Opening "
		var buf = new StringBuf();
		while (true) {
			var c = peek();
			if (c == -1)
				throw new LexerError(UnterminatedString, mkPos(start, start));
			if (c == '"'.code) {
				pos++;
				break;
			}
			if (c == "\\".code) {
				buf.addChar(c);
				pos++;
				var n = peek();
				if (n == -1)
					throw new LexerError(UnterminatedString, mkPos(start, start));
				buf.addChar(n);
				pos++;
				continue;
			}
			copyChar(buf);
		}
		return mk(start, Const(CString(unescapeAt(buf.toString(), start), SDoubleQuotes)));
	}

	// A single-quoted string: read raw (with ${} via codeString), then unescaped
	function readSingleString(start:Int):TokenInfo {
		pos++; // Opening '
		var buf = new StringBuf();
		while (true) {
			var c = peek();
			if (c == -1)
				throw new LexerError(UnterminatedString, mkPos(start, start));
			if (c == "'".code) {
				pos++;
				break;
			}
			if (c == "\\".code) {
				buf.addChar(c);
				pos++;
				var n = peek();
				if (n == -1)
					throw new LexerError(UnterminatedString, mkPos(start, start));
				buf.addChar(n);
				pos++;
				continue;
			}
			if (c == "$".code) {
				if (peek(1) == "$".code) {
					buf.addChar("$".code);
					buf.addChar("$".code);
					pos += 2;
					continue;
				}
				if (peek(1) == "{".code) {
					var dollarPos = pos;
					buf.addChar("$".code);
					buf.addChar("{".code);
					pos += 2;
					codeString(buf, dollarPos);
					continue;
				}
				buf.addChar("$".code); // Lone '$'
				pos++;
				continue;
			}
			copyChar(buf);
		}
		return mk(start, Const(CString(unescapeAt(buf.toString(), start), SSingleQuotes)));
	}

	// Copy a balanced interpolation region verbatim.
	function codeString(buf:StringBuf, pmin:Int):Void {
		var open = 0;
		while (true) {
			var c = peek();
			if (c == -1)
				throw new LexerError(UnclosedCode, mkPos(pmin, pmin));
			if (c == "{".code) {
				buf.addChar(c);
				pos++;
				open++;
				continue;
			}
			if (c == "}".code) {
				buf.addChar(c);
				pos++;
				if (open > 0) {
					open--;
					continue;
				}
				return; // Matched closing brace
			}
			if (c == '"'.code) {
				var qpos = pos;
				buf.addChar('"'.code);
				pos++;
				scanRawDouble(buf, qpos);
				buf.addChar('"'.code);
				continue;
			}
			if (c == "'".code) {
				var qpos = pos;
				buf.addChar("'".code);
				pos++;
				scanRawSingle(buf, qpos);
				buf.addChar("'".code);
				continue;
			}
			if (c == "/".code) {
				if (peek(1) == "*".code) {
					// Block comment: consumed and discarded
					var cpos = pos;
					pos += 2;
					skipBlockComment(cpos);
					continue;
				}
				if (peek(1) == "/".code) {
					// Line comment: stored
					buf.addChar("/".code);
					buf.addChar("/".code);
					pos += 2;
					while (pos < len && peek() != "\n".code && peek() != "\r".code)
						copyChar(buf);
					continue;
				}
				buf.addChar("/".code);
				pos++;
				continue;
			}
			copyChar(buf);
		}
	}

	// Nested double-quoted string body inside ${...}: append raw content (no quotes), consume closing "
	function scanRawDouble(buf:StringBuf, pmin:Int):Void {
		while (true) {
			var c = peek();
			if (c == -1)
				throw new LexerError(UnterminatedString, mkPos(pmin, pmin));
			if (c == '"'.code) {
				pos++;
				return;
			}
			if (c == "\\".code) {
				buf.addChar(c);
				pos++;
				var n = peek();
				if (n == -1)
					throw new LexerError(UnterminatedString, mkPos(pmin, pmin));
				buf.addChar(n);
				pos++;
				continue;
			}
			copyChar(buf);
		}
	}

	// Nested single-quoted string body inside ${...}
	function scanRawSingle(buf:StringBuf, pmin:Int):Void {
		while (true) {
			var c = peek();
			if (c == -1)
				throw new LexerError(UnterminatedString, mkPos(pmin, pmin));
			if (c == "'".code) {
				pos++;
				return;
			}
			if (c == "\\".code) {
				buf.addChar(c);
				pos++;
				var n = peek();
				if (n == -1)
					throw new LexerError(UnterminatedString, mkPos(pmin, pmin));
				buf.addChar(n);
				pos++;
				continue;
			}
			if (c == "$".code) {
				if (peek(1) == "$".code) {             
					buf.addChar("$".code);
					buf.addChar("$".code);
					pos += 2;
					continue;
				}
				if (peek(1) == "{".code) {
					var dollarPos = pos;
					buf.addChar("$".code);
					buf.addChar("{".code);
					pos += 2;
					codeString(buf, dollarPos);
					continue;
				}
				buf.addChar("$".code);
				pos++;
				continue;
			}
			copyChar(buf);
		}
	}

	// Consume a /*... */ comment, discarding it (used inside codeString)
	function skipBlockComment(pmin:Int):Void {
		while (true) {
			var c = peek();
			if (c == -1)
				throw new LexerError(UnclosedComment, mkPos(pmin, pmin));
			if (c == "*".code && peek(1) == "/".code) {
				pos += 2;
				return;
			}
			pos++;
		}
	}

	// /472, unescape (Ast), re-raising Invalid_escape_sequence as a lexer Invalid_escape
	function unescapeAt(raw:String, pmin:Int):String {
		try {
			return Ast.unescape(raw);
		} catch (e:InvalidEscapeSequence) {
			throw new LexerError(InvalidEscape(e.c, e.escMsg), mkPos(pmin + e.i, pmin + e.i));
		}
	}

	function readRegexp(start:Int):TokenInfo {
		pos += 2;
		var buf = new StringBuf();
		while (true) {
			var c = peek();
			if (c == -1 || c == "\n".code || c == "\r".code)
				throw new LexerError(UnterminatedRegexp, mkPos(start, start));
			if (c == "\\".code) {
				var n = peek(1);
				if (n == -1)
					throw new LexerError(UnterminatedRegexp, mkPos(start, start));
				switch (n) {
					case "/".code: buf.addChar("/".code); pos += 2;
					case "r".code: buf.addChar("\r".code); pos += 2;
					case "n".code: buf.addChar("\n".code); pos += 2;
					case "t".code: buf.addChar("\t".code); pos += 2;
					case "\\".code | "$".code | ".".code | "*".code | "+".code | "^".code | "|".code | "{".code | "}".code | "[".code | "]".code
						| "(".code | ")".code | "?".code | "-".code | "w".code | "W".code | "b".code | "B".code | "s".code | "S".code
						| "d".code | "D".code | "x".code:
						buf.addChar("\\".code);
						buf.addChar(n);
						pos += 2;
					case _ if (isDigit(n)): // Include decimal digits in the identifier character class.
						buf.addChar("\\".code);
						buf.addChar(n);
						pos += 2;
					case "u".code | "U".code if (isHex(peek(2)) && isHex(peek(3)) && isHex(peek(4)) && isHex(peek(5))):
						buf.addChar("\\".code);
						buf.addChar(n);
						buf.addChar(peek(2));
						buf.addChar(peek(3));
						buf.addChar(peek(4));
						buf.addChar(peek(5));
						pos += 6;
					case _: // Any other escape: an invalid character, the backslash (92)
						throw new LexerError(InvalidCharacter("\\".code), mkPos(pos + 1, pos + 1));
				}
				continue;
			}
			if (c == "/".code) {
				pos++;
				break;
			}
			copyChar(buf);
		}
		// The token ends at the closing slash and its options lie past it.
		var pmax = pos;
		var opt = new StringBuf();
		while (true) {
			var c = peek();
			switch (c) {
				case "g".code | "i".code | "m".code | "s".code | "u".code:
					opt.addChar(c);
					pos++;
				case _ if (isLower(c)):
					throw new LexerError(InvalidOption, mkPos(pos, pos));
				case _:
					var ti = new TokenInfo(Const(CRegexp(buf.toString(), opt.toString())), mkPos(start, pmax));
					ti.rawPmin = start;
					return ti;
			}
		}
	}

	function readBlockComment(start:Int):TokenInfo {
		pos += 2;
		var cstart = pos;
		while (true) {
			var c = peek();
			if (c == -1)
				throw new LexerError(UnclosedComment, mkPos(start, start));
			if (c == "*".code && peek(1) == "/".code) {
				var content = src.substr(cstart, pos - cstart);
				pos += 2;
				return mk(start, Comment(content));
			}
			pos++;
		}
	}

	function readLineComment(start:Int):TokenInfo {
		pos += 2;
		var cstart = pos;
		while (pos < len && peek() != "\n".code && peek() != "\r".code)
			pos++;
		return mk(start, CommentLine(src.substr(cstart, pos - cstart)));
	}

	// Payload is the ident after '#'. (The dotted form is recognized for #if conditions.)
	// '#', ident, the MAIN token uses the non-dotted `ident`. The dotted
	function sharp(start:Int):TokenInfo {
		pos++;
		var s = pos;
		while (isIdentChar(peek()))
			pos++;
		return mk(start, Sharp(src.substr(s, pos - s)));
	}

	function dollar(start:Int):TokenInfo {
		pos++;
		var s = pos;
		while (isIdentChar(peek()))
			pos++;
		return mk(start, Dollar(src.substr(s, pos - s)));
	}

	// Emits a single '>' (OpGt) and the parser recombines contextually.

	function symbol(start:Int):TokenInfo {
		var c = peek();
		switch (c) {
			case "+".code:
				if (peek(1) == "+".code) { pos += 2; return mk(start, TUnop(Increment)); }
				if (peek(1) == "=".code) { pos += 2; return mk(start, TBinop(OpAssignOp(OpAdd))); }
				pos++; return mk(start, TBinop(OpAdd));
			case "-".code:
				if (peek(1) == "-".code) { pos += 2; return mk(start, TUnop(Decrement)); }
				if (peek(1) == "=".code) { pos += 2; return mk(start, TBinop(OpAssignOp(OpSub))); }
				if (peek(1) == ">".code) { pos += 2; return mk(start, Arrow); }
				pos++; return mk(start, TBinop(OpSub));
			case "*".code:
				if (peek(1) == "=".code) { pos += 2; return mk(start, TBinop(OpAssignOp(OpMult))); }
				pos++; return mk(start, TBinop(OpMult));
			case "/".code:
				if (peek(1) == "=".code) { pos += 2; return mk(start, TBinop(OpAssignOp(OpDiv))); }
				pos++; return mk(start, TBinop(OpDiv));
			case "%".code:
				if (peek(1) == "=".code) { pos += 2; return mk(start, TBinop(OpAssignOp(OpMod))); }
				pos++; return mk(start, TBinop(OpMod));
			case "=".code:
				if (peek(1) == "=".code) { pos += 2; return mk(start, TBinop(OpEq)); }
				if (peek(1) == ">".code) { pos += 2; return mk(start, TBinop(OpArrow)); }
				pos++; return mk(start, TBinop(OpAssign));
			case "!".code:
				if (peek(1) == "=".code) { pos += 2; return mk(start, TBinop(OpNotEq)); }
				pos++; return mk(start, TUnop(Not));
			case "<".code:
				if (peek(1) == "<".code && peek(2) == "=".code) { pos += 3; return mk(start, TBinop(OpAssignOp(OpShl))); }
				if (peek(1) == "<".code) { pos += 2; return mk(start, TBinop(OpShl)); }
				if (peek(1) == "=".code) { pos += 2; return mk(start, TBinop(OpLte)); }
				pos++; return mk(start, TBinop(OpLt));
			case ">".code:
				pos++; return mk(start, TBinop(OpGt)); // Single-char only
			case "&".code:
				if (peek(1) == "&".code && peek(2) == "=".code) { pos += 3; return mk(start, TBinop(OpAssignOp(OpBoolAnd))); }
				if (peek(1) == "&".code) { pos += 2; return mk(start, TBinop(OpBoolAnd)); }
				if (peek(1) == "=".code) { pos += 2; return mk(start, TBinop(OpAssignOp(OpAnd))); }
				pos++; return mk(start, TBinop(OpAnd));
			case "|".code:
				if (peek(1) == "|".code && peek(2) == "=".code) { pos += 3; return mk(start, TBinop(OpAssignOp(OpBoolOr))); }
				if (peek(1) == "|".code) { pos += 2; return mk(start, TBinop(OpBoolOr)); }
				if (peek(1) == "=".code) { pos += 2; return mk(start, TBinop(OpAssignOp(OpOr))); }
				pos++; return mk(start, TBinop(OpOr));
			case "^".code:
				if (peek(1) == "=".code) { pos += 2; return mk(start, TBinop(OpAssignOp(OpXor))); }
				pos++; return mk(start, TBinop(OpXor));
			case "~".code:
				pos++; return mk(start, TUnop(NegBits));
			case "?".code:
				if (peek(1) == "?".code && peek(2) == "=".code) { pos += 3; return mk(start, TBinop(OpAssignOp(OpNullCoal))); }
				if (peek(1) == "?".code) { pos += 2; return mk(start, TBinop(OpNullCoal)); }
				if (peek(1) == ".".code) { pos += 2; return mk(start, QuestionDot); }
				pos++; return mk(start, Question);
			case ".".code:
				if (peek(1) == ".".code && peek(2) == ".".code) { pos += 3; return mk(start, TSpread); }
				pos++; return mk(start, Dot);
			case ";".code: pos++; return mk(start, Semicolon);
			case ":".code: pos++; return mk(start, DblDot);
			case ",".code: pos++; return mk(start, Comma);
			case "[".code: pos++; return mk(start, BkOpen);
			case "]".code: pos++; return mk(start, BkClose);
			case "{".code: pos++; return mk(start, BrOpen);
			case "}".code: pos++; return mk(start, BrClose);
			case "(".code: pos++; return mk(start, POpen);
			case ")".code: pos++; return mk(start, PClose);
			case "@".code: pos++; return mk(start, At);
			case _:
				// The error reports the decoded CODE POINT. hxc reads UTF-16 units, so an astral character
				// arrives as its high SURROGATE; decode it so an emoji reports 0x1F600, not 0xD83D.
				var cp = c;
				if (c >= 0xD800 && c <= 0xDBFF) {
					var lo = peek(1);
					if (lo >= 0xDC00 && lo <= 0xDFFF) cp = 0x10000 + ((c - 0xD800) << 10) + (lo - 0xDC00);
				}
				throw new LexerError(InvalidCharacter(cp), mkPos(start, start));
		}
	}

	/** Offset of a `<` whose markup scan ran off the end, or -1. Read once by lexAll. */
	public var markupFailedAt:Int = -1;
	/** The error the declined scan met, to be raised where the parser asks for the literal. */
	public var markupFailedErr:Null<LexerError> = null;

	public function tryReadMarkupLiteral():Null<Array<TokenInfo>> {
		var save = pos;
		while (true) {
			var c = peek();
			if (c == " ".code || c == "\t".code || c == "\n".code || c == "\r".code)
				pos++;
			else
				break;
		}
		var start = pos;
		if (peek() != "<".code) {
			pos = save;
			return null;
		}
		// A markup name may be empty (the fragment form), so every `<` at a markup position starts the
		// scan
		// - `{} < 3` at statement position is an unterminated markup literal, not a comparison. No
		// name-start character is required: the comparisons never reach this point, because their `<`
		// follows a value token that canStartMarkup already excludes.
		// `<=` and `<<` are single tokens, so the grammar's `<` rule never fires on them and neither does
		// this.
		var n0 = peek(1);
		if (n0 == "=".code || n0 == "<".code) {
			pos = save;
			return null;
		}
		var xml = try lexXml() catch (e:LexerError) {
			// An unterminated scan is not a verdict the LEXER gets to make: markup is scanned only when the
			// parser asks for it. Rewind and hand back the `<`, marked, so the parser raises this exactly
			// where it reads the markup literal.
			// A malformed byte inside the span declines the same way: the decoder reaches it only if the
			// parser asks for markup at this `<`, and at a declaration position it never does - it reports
			// the `<` itself and stops before the byte.
			if (!e.msg.match(UnterminatedMarkup) && !e.msg.match(MalformedFile)) throw e;
			pos = save;
			markupFailedAt = start;
			markupFailedErr = e;
			return null;
		};
		var end = pos;
		// A markup literal builds the EMeta node directly and has no tokens here, so this prefix is
		// synthetic either way. It must still be CONTIGUOUS: the grammar reads a metadata name as parts
		// that each begin where the previous one ended, so the ':' must start where the '@' ends, not
		// where it starts. The '@' keeps the '<' span the entry uses, and the rest are empty at its end,
		// so the entry position unions back to exactly that span.
		var atPos = mkPos(start, start + 1);
		var afterAt = mkPos(start + 1, start + 1);
		var at = new TokenInfo(At, atPos);
		at.markupSynthetic = true;
		return [
			at,
			new TokenInfo(DblDot, afterAt),
			new TokenInfo(Const(CIdent("markup")), afterAt),
			new TokenInfo(Const(CString(xml, SDoubleQuotes)), mkPos(start, end)),
		];
	}

	/** Inline `<xml>` markup scan. `pos` must be at the opening `<`. Returns the raw markup string; leaves `pos` after the literal. */
	public function lexXml():String {
		var p = pos; // At '<'
		pos++; // Consume '<'
		var nameEnd = readXmlNameAt(pos);
		var name = src.substring(pos, nameEnd);
		pos = nameEnd;
		var buf = new StringBuf();
		buf.add("<");
		buf.add(name);
		var openTag = "<" + name;
		var closeTag = "</" + name + ">";
		notXml(buf, 0, name != "", openTag, closeTag, p);
		return buf.toString();
	}

	function readXmlNameAt(p:Int):Int {
		if (p >= len || !isXmlNameStart(src.charCodeAt(p)))
			return p;
		p++;
		while (p < len && isXmlNameChar(src.charCodeAt(p)))
			p++;
		return p;
	}

	function notXml(buf:StringBuf, depth:Int, inOpen:Bool, openTag:String, closeTag:String, markupStart:Int):Void {
		while (true) {
			if (pos >= len)
				throw new LexerError(UnterminatedMarkup, mkPos(markupStart, markupStart));
			var c = peek();
			if (c == "<".code && peek(1) == "/".code) {
				var ne = readXmlNameAt(pos + 2);
				if (ne < len && src.charCodeAt(ne) == ">".code) {
					var s = src.substring(pos, ne + 1);
					buf.add(s);
					pos = ne + 1;
					if (s == closeTag) {
						if (depth == 0)
							return;
						depth--;
						inOpen = false;
					} else
						inOpen = false;
					continue;
				}
			}
			if (c == "<".code && isXmlNameStart(peek(1))) {
				var ne = readXmlNameAt(pos + 1);
				var s = src.substring(pos, ne);
				buf.add(s);
				pos = ne;
				if (s == openTag) {
					depth++;
					inOpen = true;
				} else
					inOpen = false;
				continue;
			}
			if (c == "/".code && peek(1) == ">".code) {
				buf.add("/>");
				pos += 2;
				if (inOpen)
					depth--;
				if (depth < 0)
					return;
				inOpen = false;
				continue;
			}
			// Bare '<': the opening
			// rule precedes the single-char rule and wins the length-1 tie, resetting inOpen.
			if (c == "<".code) {
				buf.addChar(c);
				pos++;
				if ("<" == openTag) {
					depth++;
					inOpen = true;
				} else
					inOpen = false;
				continue;
			}
			// Single '/' | '>' or any other run: store one char (inOpen preserved)
			copyChar(buf);
		}
	}
}
