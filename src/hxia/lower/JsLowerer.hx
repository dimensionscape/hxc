package hxia.lower;

import hxia.cppia.ModuleIR;
import hxia.cppia.OpTree;
import hxia.cppia.Decoder;
import hxia.cppia.Kind;
import hxia.cppia.Typer;
import hxia.lower.JsValues.*;

// T1 tier: lower a decoded ModuleIR to JS source, evaluated at load. This is the trusted-fast
// counterpart to the T3 interpreter (src/hxia/interp): the same ModuleIR, but each op is emitted as
// JS text instead of compiled to a Haxe closure, so the semantics follow the interpreter op-for-op
// and T1 output must be identical to T3.
//
// COVERED: literals, locals, all binary/unary ops, blocks, if/while/switch, break/continue, return,
// try/throw, local closures, arrays, script classes (constructors + prototype methods +
// inheritance), statics, script enums and host enums. An unhandled op throws a LowerError naming it, so
// a gap is visible rather than silently emitting wrong code.
//
// js has one number, so the kinds a Typer reads from the module decide where an Int wraps, where a null
// is 0 and which of the checks in JsValues a comparison needs.
//
// The emitted module is a function `($host) => { ...decls...; run main }`. Script classes live in
// SC (JS constructor functions), script statics in SS, static vars in SV, interned no-arg enum
// values in EI. Host access goes through the `$host` seam ($new/$mem/$gs/$isType/$classof fall back
// to it). Every interpreter local `id` becomes a JS `var L<id>` in its function scope (ids are
// per-function).
class LowerError {
	public var message:String;
	public function new(m:String) this.message = m;
}

// Output buffer that also remembers the source anchors (file id into the string table + 1-based line).
// An anchor travels as a mark inside the text, so a piece of js can be rendered on its own and put
// anywhere; finish() takes the marks out and finds the generated line each ended up on. Anchors only
// exist when the module came from a text (debug) artifact - binary cppia carries no positions - and
// feed the source map appended after emission.
private class MapBuf {
	// Characters that JSON escapes, so no literal of the module's holds one
	static inline final OPEN = "\x01";
	static inline final CLOSE = "\x02";

	final b = new StringBuf();
	public var line:Int = 0;
	public final anchors:Map<Int, {f:Int, l:Int}> = new Map();
	public var hasAnchors:Bool = false;

	public function new() {}

	public inline function add(s:String):Void
		b.add(s);

	public function mark(f:Int, l:Int):Void
		if (f != 0)
			b.add(OPEN + f + ":" + l + CLOSE);

	// First anchor on a generated line wins: it is the statement/expression the line starts
	// with, which is what a stack trace pointing at this line should resolve to.
	public function finish():String {
		var text = b.toString();
		if (text.indexOf(OPEN) < 0)
			return text;
		var out = new StringBuf();
		for (i => piece in text.split(OPEN)) {
			if (i > 0) {
				var at = piece.indexOf(CLOSE), colon = piece.indexOf(":");
				if (!anchors.exists(line))
					anchors.set(line, {f: Std.parseInt(piece.substr(0, colon)), l: Std.parseInt(piece.substring(colon + 1, at))});
				hasAnchors = true;
				piece = piece.substr(at + 1);
			}
			out.add(piece);
			var nl = piece.indexOf("\n");
			while (nl >= 0) {
				line++;
				nl = piece.indexOf("\n", nl + 1);
			}
		}
		return out.toString();
	}

	public function toString():String
		return b.toString();
}

private typedef Place = {read:String, write:String->String, once:String->String};

class JsLowerer {
	final strings:Array<String>;
	final types:Array<String>;
	final tree:ModuleTree;
	// Fully-qualified names of script statics ("Class.method"), so a CALLSTATIC to one is a direct
	// call rather than a host dispatch.
	final scriptStatics:Map<String, Bool> = new Map();
	var buf:MapBuf;
	// Nesting counter for generated temporaries ($s0/$e0, ...) so nested switches/tries never collide.
	var switchDepth = 0;
	// "Enum.Ctor" -> constructor index, for CREATEENUM/FENUM.
	final enumCtorIndex:Map<String, Int> = new Map();
	final enumCtorArity:Map<String, Int> = new Map();

	// Types the host provides natively (Math, haxe.Json, haxe.format.JsonParser, ...). The cppia may
	// still carry a decl copy of such a type as DCE fallout, but running that copy would re-execute
	// inlined internals that do not work off-target, so a call to one must go to the host - the same
	// rule the interpreter applies via registry.neutralStaticClass.
	final isNeutralStatic:String->Bool;
	// Sets the kind of every op, which the js needs where an Int wraps or a null is a number
	final typer:Typer;
	// "Class.var" of every static var the module declares; any other is the host's
	final scriptStaticVars:Map<String, Bool> = new Map();
	// What the function being emitted returns
	var returns:Kind = KVoid;

	public function new(ir:ModuleIR, ?isNeutralStatic:String->Bool) {
		this.isNeutralStatic = isNeutralStatic != null ? isNeutralStatic : function(_) return false;
		this.strings = [for (b in ir.strings) b.getString(0, b.length)];
		this.types = [for (b in ir.types) b.getString(0, b.length)];
		this.tree = Decoder.decode(ir);
		this.typer = new Typer(tree, strings, types, hxia.HostSignatures.sandboxed());
		for (d in tree.decls)
			for (f in d.fields)
				if (f.kind == "var" && f.ints[0] == 1 && f.ints[3] != 1)
					scriptStaticVars.set(types[d.ints[0]] + "." + strings[f.ints[4]], true);
		for (d in tree.decls)
			if (d.kind == "class") {
				var cn = types[d.ints[0]];
				if (this.isNeutralStatic(cn))
					continue;
				for (f in d.fields)
					if (f.kind == "function" && f.ints[0] == 1 && f.body != null)
						scriptStatics.set(cn + "." + strings[f.ints[2]], true);
			}
	}

	public static function lower(ir:ModuleIR, ?isNeutralStatic:String->Bool):String
		return new JsLowerer(ir, isNeutralStatic).emit();

	function emit():String {
		buf = new MapBuf();
		buf.add("(function($host){\n\"use strict\";\nfunction $std(v){ return $host.text(v); }\n" + JsValues.PRELUDE);
		// SC: script classes (constructor functions), SS: script statics (functions),
		// SV: script static vars. The runtime helpers mirror the interpreter's construct/callMember/
		// getStatic: prefer the script world, fall back to the host seam.
		buf.add("var SC = {}, SS = {}, SV = {};\n");
		buf.add("function $new(t, args){ var c = SC[t]; if (c) { var o = new c(); if (o.__ctor) o.__ctor.apply(o, args); return o; } return $host.construct(t, args); }\n");
		// A store the cppia inlines from Bytes.set is `<recv>.b[i] = v`; mask to 0..255 when the
		// receiver is a byte buffer, as the interpreter does at its ARRAYI store.
		buf.add("function $bset(o, i, v){ $fld(o, \"b\")[i] = $host.isBytes(o) ? (v & 0xFF) : v; return v; }\n");
		// A thrown instance of a script class that extends haxe.Exception keeps the host's exception in
		// __err, which answers for the members the script does not define itself.
		// A member call dispatches directly only on a SCRIPT instance (tagged __sc); every host value
		// goes through the seam so the registry's bindings win, exactly as the interpreter's mediator
		// does. Preferring the native JS method here would silently bypass bindings that exist because
		// the native one differs (e.g. String.substr, whose omitted length arrives as an explicit null).
		buf.add("function $mem(o, m, args){ if (o == null) throw \"Null Object Reference\"; if (o.__sc === true) { if (typeof o[m] === \"function\") return o[m].apply(o, args);"
			+ " if (o.__err) return $host.callMember(o.__err, m, args); } return $host.callMember(o, m, args); }\n");
		buf.add("function $gs(k, t, m){ if (Object.prototype.hasOwnProperty.call(SV, k)) return SV[k]; if (SS[k]) return SS[k]; return $host.getStatic(t, m); }\n");
		// Reading `o.method` as a value yields a bound method in Haxe, but a plain JS property read
		// yields the unbound function - calling it later loses `this` (Lambda.array({iterator: m.keys})
		// then sees an undefined receiver). Bind on read, caching per script instance so repeated reads
		// give the same closure (Reflect.compareMethods), exactly as the interpreter does. An own
		// function-valued field is already a closure and may be reassigned, so it is returned raw - only
		// PROTOTYPE methods are bound and cached (the interpreter caches methods, never fields; caching a
		// field would keep serving the stale closure after reassignment).
		// A host value is asked of the Mediator first when the application set a policy, as the
		// interpreter always does.
		buf.add("var $guarded = $host.isGuarded();\n");
		buf.add("function $set(o, n, v){ if (o == null) throw \"Null Object Reference\"; if (o.__sc === true) return o[n] = v; return $host.setField(o, n, v); }\n");
		buf.add("function $fld(o, n){ if (o == null) throw \"Null Object Reference\"; if ($guarded && o.__sc !== true) $host.getField(o, n);"
			+ " var v = o[n]; if (v === undefined) return o.__err ? $fld(o.__err, n) : null; if (typeof v !== \"function\") return v;"
			+ " if (o.__sc === true) { if (Object.prototype.hasOwnProperty.call(o, n)) return v;"
			+ " var c = o.__b || (o.__b = {}); return c[n] || (c[n] = v.bind(o)); } return v.bind(o); }\n");
		// A script class is a JS constructor, so `is` against it is a prototype-chain test.
		buf.add("function $isType(v, t){ if (t === \"Dynamic\") return true; var c = SC[t]; if (c && v instanceof c) return true;"
			+ " if (v != null && v.__sc === true) return v.__ifs !== undefined && v.__ifs[t] === true;"
			+ " if (ED[t]) return v != null && v.__e === t; return $host.isOfType(v, t); }\n");
		// The index and a parameter of an enum value of the module or of the host
		buf.add("function $ix(e){ if (e == null) throw \"Null Object Reference\"; return e.__i !== undefined ? e.__i : $host.enumIndexOf(e); }\n");
		buf.add("function $pr(e, i){ return e.__p !== undefined ? e.__p[i] : $host.enumParam(e, i); }\n");

		buf.add("function $classof(t){ var c = SC[t]; if (c) return c; var e = ED[t]; if (e) return e; return $host.classOf(t); }
");
		// A script enum value: {__e type, __i index, __n ctor name, __p params}. A no-argument
		// constructor is interned per type+name so `A == A` holds, as it does in the interpreter.
		buf.add("var EI = {};\n");
		// The shared prototype carries toString so an enum stringifies as `Ctor(a,b)` like Haxe, and
		// keeps it off the own-field set that Reflect.fields reports. A null parameter must print as
		// "null" (JS Array.join renders null as ""), matching Haxe.
		buf.add("var EP = { toString: function(){ if (!this.__p.length) return this.__n;"
			+ " var s = []; for (var i = 0; i < this.__p.length; i++) { var x = this.__p[i]; s.push($str(x)); }"
			+ " return this.__n + \"(\" + s.join(\",\") + \")\"; } };\n");
		buf.add("function $mkE(t, i, n, p){ var o = Object.create(EP); o.__e = t; o.__i = i; o.__n = n; o.__p = p; return o; }\n");
		buf.add("function $enum(t, i, n, p){ if (p.length === 0) { var k = t + \".\" + n; var s = EI[k]; if (!s) { s = EI[k] = $mkE(t, i, n, []); } return s; } return $mkE(t, i, n, p); }\n");
		// Enum constructor indices, so CREATEENUM/FENUM can resolve a ctor name to its index.
		for (d in tree.decls) {
			if (d.kind != "enum")
				continue;
			var en = types[d.ints[0]];
			for (i in 0...d.enumCtors.length) {
				enumCtorIndex.set(en + "." + strings[d.enumCtors[i][0]], i);
				enumCtorArity.set(en + "." + strings[d.enumCtors[i][0]], d.enumCtors[i][1]);
			}
		}
		// Pass 1: allocators, so a forward reference between classes resolves.
		for (d in tree.decls) {
			if (d.kind == "enum")
				continue;
			if (d.kind != "class" && d.kind != "interface")
				throw new LowerError("decl kind '" + d.kind + "' not lowered yet");
			buf.add("SC[" + jsStr(types[d.ints[0]]) + "] = function(){ " + allocation(d) + "};\n");
		}
		// Pass 2: prototype chains (extends), before any method is attached.
		for (d in tree.decls) {
			if (d.kind == "enum")
				continue;
			var superId = d.ints[1];
			if (superId >= 0 && superId < types.length) {
				var cn = jsStr(types[d.ints[0]]), sn = jsStr(types[superId]);
				buf.add("if (SC[" + sn + "]) { SC[" + cn + "].prototype = Object.create(SC[" + sn
					+ "].prototype); SC[" + cn + "].prototype.constructor = SC[" + cn + "]; }\n");
			}
		}
		// Tag script prototypes (after the chains are built, since Object.create replaces them) so
		// $mem can tell a script instance from a host value, and carry the class name so reflection
		// over a script type can answer getClass/getClassName without a side table.
		for (d in tree.decls)
			if (d.kind != "enum") {
				var cn = jsStr(types[d.ints[0]]);
				if (d.kind == "interface")
					buf.add("SC[" + cn + "].__iface = true;\n");
				// Without a toString of its own an instance prints its class's name, as on hxcpp
				if (!hasScriptSuper(d))
					buf.add("SC[" + cn + "].prototype.toString = function(){ return this.__err ? $str(this.__err) : this.__cname; };\n");
				buf.add("SC[" + cn + "].prototype.__sc = true; SC[" + cn + "].prototype.__cname = " + cn
					+ "; SC[" + cn + "].__cname = " + cn + ";\n");
				// The transitive interface set, as prototype flags for $isType.
				var ifs = transitiveInterfaces(d);
				if (ifs.length > 0)
					buf.add("SC[" + cn + "].prototype.__ifs = {" + [for (nm in ifs) jsStr(nm) + ": true"].join(", ") + "};\n");
				// The Type.getInstanceFields list, in the interpreter's order (super chain first,
				// vars then methods per class, extern property vars dropped, deduplicated). Instance
				// vars live on instances, not the prototype, so the host cannot derive this itself.
				buf.add("SC[" + cn + "].__ifields = [" + [for (nm in instanceFieldList(d)) jsStr(nm)].join(", ") + "];\n");
			}
		// Hand the script tables to the host so Type.*/Reflect.* over a script value are answered by
		// the script world, as the interpreter's typeReflect does.
		// Script-enum descriptors (constructor names/arities + __meta__), so the host can answer
		// resolveEnum/createEnum/getEnumConstructs/rtti-Meta for enums that exist only in this module.
		buf.add("var ED = {};
");
		for (d in tree.decls) {
			if (d.kind != "enum")
				continue;
			var en = types[d.ints[0]];
			var names = [for (c in d.enumCtors) jsStr(strings[c[0]])];
			var arities = [for (c in d.enumCtors) Std.string(c[1])];
			buf.add("ED[" + jsStr(en) + "] = {__ename: " + jsStr(en) + ", ctors: [" + names.join(", ") + "], arity: [" + arities.join(", ") + "]};
");
			if (d.enumMeta != null) {
				buf.add("ED[" + jsStr(en) + "].__meta__ = ");
				emitExpr(d.enumMeta);
				buf.add(";
");
			}
		}
		buf.add("$host.bindTables(SC, SS, SV, ED, $enum);
");
		// Pass 3: members (instance methods onto the prototype, statics into SS).
		for (d in tree.decls)
			emitClassMembers(d);
		// Pass 4: static var initializers, in declaration order (the interpreter's pendingStatics). Each
		// holds its type's zero until then, which an earlier initializer may read.
		for (d in tree.decls)
			for (f in d.fields)
				if (f.kind == "var" && f.ints[0] == 1 && f.ints[3] != 1)
					buf.add("SV[" + jsStr(types[d.ints[0]] + "." + strings[f.ints[4]]) + "] = " + zeroOf(f.ints[5]) + ";\n");
		for (d in tree.decls) {
			var cn = types[d.ints[0]];
			for (f in d.fields) {
				if (f.kind != "var" || f.ints[0] != 1 || f.ints[3] == 1)
					continue;
				var vn = strings[f.ints[4]];
				if (f.body != null)
					buf.add("SV[" + jsStr(cn + "." + vn) + "] = " + as(f.body, typer.typeKind(f.ints[5])) + ";\n");
				// The inlined haxe.rtti.Meta accessors read __meta__ as a direct field off the
				// class token, so attach it to the constructor too.
				if (vn == "__meta__" && d.kind != "enum")
					buf.add("SC[" + jsStr(cn) + "].__meta__ = SV[" + jsStr(cn + ".__meta__") + "];
");
			}
		}
		// Class __init__ static initializers run after the static vars exist, before main - the
		// interpreter's initStatics/pendingInits ordering.
		for (d in tree.decls) {
			var cn = types[d.ints[0]];
			for (f in d.fields)
				if (f.kind == "function" && f.body != null && strings[f.ints[2]] == "__init__")
					buf.add("SS[" + jsStr(cn + ".__init__") + "]();\n");
		}
		if (tree.hasMain && tree.main != null) {
			buf.add("return function(){ ");
			emitExpr(tree.main);
			buf.add("; };\n");
		} else {
			buf.add("return function(){};\n");
		}
		buf.add("})");
		var out = buf.finish();
		// A text (debug) module carries positions; turn its anchors into an inline source
		// map so a stack trace through the eval'd code points at .hx lines (node needs
		// --enable-source-maps, and the sourceURL is what keys its source-map cache).
		if (buf.hasAnchors)
			out += sourceMapTail();
		return out;
	}

	// The v3 source map for the anchors collected during emission: one column-0 segment per
	// anchored generated line, VLQ delta-encoded. sources are the script's own file names
	// from the string table.
	function sourceMapTail():String {
		var files:Array<String> = [];
		var fileIdx:Map<Int, Int> = new Map();
		var mappings = new StringBuf();
		var pf = 0, pl = 0;
		for (gl in 0...buf.line + 1) {
			if (gl > 0)
				mappings.add(";");
			var a = buf.anchors.get(gl);
			if (a == null)
				continue;
			if (!fileIdx.exists(a.f)) {
				fileIdx.set(a.f, files.length);
				files.push(strings[a.f]);
			}
			var fi = fileIdx.get(a.f);
			var sl = a.l - 1; // The map is 0-based, cppia lines are 1-based
			// Segment fields: generated column (absolute per line), source file delta, source line delta,
			// source column (always 0, delta 0)
			mappings.add(vlq(0) + vlq(fi - pf) + vlq(sl - pl) + vlq(0));
			pf = fi;
			pl = sl;
		}
		var json = haxe.Json.stringify({
			version: 3,
			sources: files,
			names: [],
			mappings: mappings.toString()
		});
		var stem = files.length > 0 ? files[0].split("/").pop().split("\\").pop() : "module.hx";
		return "\n//# sourceURL=hxia." + stem + ".js"
			+ "\n//# sourceMappingURL=data:application/json;charset=utf-8;base64,"
			+ haxe.crypto.Base64.encode(haxe.io.Bytes.ofString(json)) + "\n";
	}

	// Base64 VLQ (source map v3): value shifted left with the sign in bit 0, then 5-bit
	// groups least-significant first, bit 5 as the continuation flag.
	static final B64 = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";

	static function vlq(v:Int):String {
		var x = v < 0 ? ((-v) << 1) | 1 : v << 1;
		var out = "";
		do {
			var d = x & 31;
			x >>>= 5;
			if (x > 0)
				d |= 32;
			out += B64.charAt(d);
		} while (x > 0);
		return out;
	}

	// The full interface set an instance of this class satisfies: direct interfaces, the super
	// chain's, and everything those interfaces extend - the interpreter's scriptClassImplements
	// BFS, computed once at lower time and emitted as prototype flags for $isType.
	function transitiveInterfaces(d:DeclNode):Array<String> {
		var byName:Map<String, DeclNode> = new Map();
		for (x in tree.decls)
			if (x.kind != "enum")
				byName.set(types[x.ints[0]], x);
		var seen:Map<String, Bool> = new Map();
		var out:Array<String> = [];
		function visit(x:Null<DeclNode>, isIface:Bool):Void {
			if (x == null)
				return;
			var name = types[x.ints[0]];
			if (isIface && !seen.exists(name)) {
				seen.set(name, true);
				out.push(name);
			}
			var nIfaces = x.ints[2];
			for (k in 0...nIfaces) {
				var idn = x.ints[3 + k];
				if (idn < 0 || idn >= types.length || seen.exists(types[idn]))
					continue;
				if (byName.exists(types[idn]))
					visit(byName.get(types[idn]), true);
				else {
					// An interface of the host's
					seen.set(types[idn], true);
					out.push(types[idn]);
				}
			}
			var superId = x.ints[1];
			if (superId >= 0 && superId < types.length)
				visit(byName.get(types[superId]), isIface);
			if (superId >= 0 && superId < types.length && types[superId] == EXCEPTION && !seen.exists(EXCEPTION)) {
				seen.set(EXCEPTION, true);
				out.push(EXCEPTION);
			}
		}
		visit(d, false);
		return out;
	}

	// Type.getInstanceFields for a script class, mirroring the interpreter's
	// ScriptClass.instanceFields(): the super chain first, then this class; per class its instance
	// vars (extern property vars dropped - VAR ints [static, read, write, extern, name, ...]) then
	// its methods; deduplicated.
	function instanceFieldList(d:DeclNode):Array<String> {
		var byName:Map<String, DeclNode> = new Map();
		for (x in tree.decls)
			if (x.kind != "enum")
				byName.set(types[x.ints[0]], x);
		var chain:Array<DeclNode> = [];
		var c:Null<DeclNode> = d;
		while (c != null) {
			chain.unshift(c);
			var superId = c.ints[1];
			c = (superId >= 0 && superId < types.length) ? byName.get(types[superId]) : null;
		}
		var out:Array<String> = [];
		for (k in chain) {
			for (f in k.fields) {
				if (f.kind != "var" || f.ints[0] == 1 || f.ints[3] == 1)
					continue;
				var nm = strings[f.ints[4]];
				if (out.indexOf(nm) < 0)
					out.push(nm);
			}
			for (f in k.fields) {
				if (f.kind != "function" || f.ints[0] == 1 || f.body == null)
					continue;
				var nm = strings[f.ints[2]];
				if (nm != "new" && out.indexOf(nm) < 0)
					out.push(nm);
			}
		}
		return out;
	}

	static inline final EXCEPTION = "haxe.Exception";

	function superNameOf(d:DeclNode):Null<String> {
		var id = d.ints[1];
		return id >= 0 && id < types.length && types[id] != "" ? types[id] : null;
	}

	function hasScriptSuper(d:DeclNode):Bool
		return superNameOf(d) != null && typer.classes.exists(superNameOf(d));

	// The first value of a var: cpp zero-initialises Int, Float and Bool, and an Int64
	function zeroOf(typeId:Int):String {
		var t = typer.typeName(typeId);
		return switch (t.substr(t.lastIndexOf(":") + 1)) {
			case "Int64" | "int64" | "UInt" | "Int32": "0";
			case _: zero(Kind.ofType(t));
		};
	}

	// What `new` does before the module's own constructor runs: every field gets its type's zero, the
	// super chain's first
	function allocation(d:DeclNode):String {
		var lines:Array<String> = [], seen:Array<String> = [];
		var c = d;
		while (true) {
			var own = [];
			for (f in c.fields) {
				if (f.kind != "var" || f.ints[0] == 1 || f.ints[3] == 1 || seen.contains(strings[f.ints[4]]))
					continue;
				seen.push(strings[f.ints[4]]);
				own.push("this[" + jsStr(strings[f.ints[4]]) + "] = " + zeroOf(f.ints[5]) + "; ");
			}
			lines.unshift(own.join(""));
			var s = superNameOf(c);
			if (s == null || s == EXCEPTION)
				return lines.join("");
			if (!typer.classes.exists(s))
				return "$host.refuseSuper(" + jsStr(types[d.ints[0]]) + ", " + jsStr(s) + "); ";
			c = typer.classes.get(s).decl;
		}
	}

	function emitClassMembers(d:DeclNode):Void {
		var cn = types[d.ints[0]];
		for (f in d.fields) {
			if (f.kind != "function" || f.body == null)
				continue;
			var name = strings[f.ints[2]];
			// __init__'s body is a raw block, not a FUN node (the interpreter compiles it directly in
			// pendingInits), so wrap it in a zero-arg function here.
			if (name == "__init__") {
				buf.add("SS[" + jsStr(cn + ".__init__") + "] = function(){ ");
				emitStmt(f.body);
				buf.add("; };\n");
				continue;
			}
			// The constructor is emitted WITH the static flag but has a `this` body, so it must be
			// matched by name before the static test (same rule as the interpreter's index()).
			if (name == "new") {
				buf.add("SC[" + jsStr(cn) + "].prototype.__ctor = ");
			} else if (f.ints[0] == 1) {
				buf.add("SS[" + jsStr(cn + "." + name) + "] = ");
			} else {
				buf.add("SC[" + jsStr(cn) + "].prototype[" + jsStr(name) + "] = ");
			}
			emitFun(f.body);
			buf.add(";\n");
		}
	}

	// A FUN op: ints = [type, argc, then per arg: nameId, id, captured, type, marker]; kids are the
	// default-value exprs (for marker==1 args, in order) followed by the body block.
	function emitFun(fun:OpNode):Void {
		var argc = fun.ints[1];
		var argIds = [];
		var defaults = [];
		var idx = 2;
		for (i in 0...argc) {
			argIds.push(fun.ints[idx + 1]);
			defaults.push(fun.ints[idx + 4] == 1);
			idx += 5;
		}
		buf.add("function(");
		for (i in 0...argc) {
			if (i > 0) buf.add(",");
			buf.add("A" + i);
		}
		buf.add("){\n");
		var outer = returns;
		returns = typer.typeKind(fun.ints[0]);
		// Bind args to their local slots, applying defaults for absent/null optional args. A host may
		// pass anything, so a number is made one here.
		var defKid = 0;
		for (i in 0...argc) {
			var k = typer.typeKind(fun.ints[2 + i * 5 + 3]);
			buf.add("var L" + argIds[i] + " = " + (defaults[i]
				? "A" + i + " == null ? " + as(fun.kids[defKid++], k) + " : " + conv("A" + i, KObj, k)
				: conv("A" + i, KObj, k)) + ";\n");
		}
		// The body is the block after the default-value kids.
		var body = fun.kids[fun.kids.length - 1];
		emitBody(body);
		returns = outer;
		buf.add("}");
	}

	// Emit a node in STATEMENT position (its value is discarded).
	function emitStmt(n:OpNode):Void {
		buf.mark(n.file, n.line);
		switch (n.op) {
			case "BLOCK":
				buf.add("{\n");
				for (k in n.kids) { emitStmt(k); buf.add(";\n"); }
				buf.add("}");
			case "TVARS":
				// No braces: a captured local is block scoped, and the rest of the block reads it
				for (i in 0...n.kids.length) {
					if (i > 0) buf.add(";\n");
					emitStmt(n.kids[i]);
				}
			case "VARDECL":
				buf.add(declare(n) + zeroOf(n.ints[3]));
			case "VARDECLI":
				buf.add(declare(n) + as(n.kids[0], typer.typeKind(n.ints[3])));
			case "++", "+++", "--", "---":
				buf.add(crement(n, false));
			case "IF":
				buf.add("if (" + as(n.kids[0], KBool) + ") ");
				emitBody(n.kids[1]);
			case "IFELSE":
				buf.add("if (" + as(n.kids[0], KBool) + ") ");
				emitBody(n.kids[1]);
				buf.add(" else ");
				emitBody(n.kids[2]);
			case "WHILE":
				// While ints[0] = normalWhile (1) vs do-while (0).
				if (n.ints[0] == 1) {
					buf.add("while (" + as(n.kids[0], KBool) + ") ");
					emitBody(n.kids[1]);
				} else {
					buf.add("do ");
					emitBody(n.kids[1]);
					buf.add(" while (" + as(n.kids[0], KBool) + ")");
				}
			case "BREAK":
				buf.add("break");
			case "CONTINUE":
				buf.add("continue");
			case "RETVAL":
				buf.add("return " + as(n.kids[0], returns));
			case "RETURN":
				buf.add("return");
			case "SWITCH":
				emitSwitchStmt(n);
			case "TRY":
				emitTry(n);
			case "THROW":
				buf.add("throw ");
				emitExpr(n.kids[0]);
			case _:
				// Any other node is an expression whose value is discarded.
				emitExpr(n);
		}
	}

	// Emit a node in EXPRESSION position (produces a JS value).
	function emitExpr(n:OpNode):Void {
		buf.mark(n.file, n.line);
		switch (n.op) {
			case "i": buf.add(Std.string(n.ints[0]));
			case "f": buf.add(strings[n.ints[0]]);
			case "s": buf.add(jsStr(strings[n.ints[0]]));
			case "true": buf.add("true");
			case "false": buf.add("false");
			case "NULL": buf.add("null");
			case "VAR": buf.add("L" + n.ints[0]);
			case "BLOCK":
				// A block in expression position: emit as a comma-expression yielding the last value.
				buf.add("(");
				for (i in 0...n.kids.length) {
					if (i > 0) buf.add(", ");
					emitExpr(n.kids[i]);
				}
				buf.add(")");
			case "SET":
				emitSet(n);
			case "+" if (n.kids[0].kind == KStr || n.kids[1].kind == KStr):
				buf.add("(" + text(render(n.kids[0]), n.kids[0].kind) + " + " + text(render(n.kids[1]), n.kids[1].kind) + ")");
			case "+", "-", "*", "/", "%", "&", "|", "^", "<<", ">>", ">>>":
				buf.add(arithmetic(n.op, render(n.kids[0]), n.kids[0].kind, render(n.kids[1]), n.kids[1].kind));
			case "<", ">", "<=", ">=":
				buf.add(order(n.op, render(n.kids[0]), n.kids[0].kind, render(n.kids[1]), n.kids[1].kind));
			case "==", "!=":
				buf.add(equality(n.op, render(n.kids[0]), n.kids[0].kind, render(n.kids[1]), n.kids[1].kind,
					n.kids[0].op == "NULL" || n.kids[1].op == "NULL"));
			case "&&", "||":
				buf.add("(" + as(n.kids[0], KBool) + " " + n.op + " " + as(n.kids[1], KBool) + ")");
			case "NEG":
				buf.add(n.kind == KInt ? "(-" + render(n.kids[0]) + " | 0)" : "(-" + as(n.kids[0], KFloat) + ")");
			case "!":
				buf.add("(!" + as(n.kids[0], KBool) + ")");
			case "~":
				buf.add("(~" + as(n.kids[0], KInt) + ")");
			case "+=", "-=", "*=", "/=", "%=", "&=", "|=", "^=", ">>=", ">>>=", "<<=":
				emitModify(n);
			case "++", "+++", "--", "---":
				buf.add(crement(n, true));
			case "ADEF":
				var k = Kind.ofItem(typer.typeName(n.ints[0]));
				buf.add("[" + [for (v in n.kids) as(v, k)].join(", ") + "]");
			case "ARRAYI":
				// Past the end hxcpp gives the zero of the items' type
				var ref = render(n.kids[0]) + "[" + as(n.kids[1], KInt) + "]";
				buf.add(n.kind == KObj || n.kind == KStr ? "(" + ref + " ?? null)" : item(ref, n.kind));
			case "CALLSTATIC":
				emitCallStatic(n);
			case "THIS":
				buf.add("this");
			case "CLASSOF":
				// A class referenced as a value: the script constructor function, else a host token.
				buf.add("$classof(" + jsStr(types[n.ints[0]]) + ")");
			case "POSINFO":
				// The auto-filled haxe.PosInfos for a `?pos` argument.
				buf.add("{fileName:" + jsStr(strings[n.ints[0]]) + ", lineNumber:" + n.ints[1]
					+ ", className:" + jsStr(strings[n.ints[2]]) + ", methodName:" + jsStr(strings[n.ints[3]]) + "}");
			case "OBJDEF":
				// An anonymous object literal: ints[0] = field count, then the name ids; kids are values.
				var count = n.ints[0];
				buf.add("{");
				for (i in 0...count) {
					if (i > 0) buf.add(", ");
					buf.add(jsStr(strings[n.ints[1 + i]]) + ": ");
					emitExpr(n.kids[i]);
				}
				buf.add("}");
			case "NEW":
				buf.add("$new(" + jsStr(types[n.ints[0]]) + ", ");
				emitArgArray(n.kids, 0);
				buf.add(")");
			case "FLINK", "FNAME":
				buf.add(typer.classes.exists(typer.typeName(n.ints[0])) ? "$fld(" + render(n.kids[0]) + ", " + jsStr(strings[n.ints[1]]) + ")"
					: item("$fld(" + render(n.kids[0]) + ", " + jsStr(strings[n.ints[1]]) + ")", n.kind));
			case "FTHISINST", "FTHISNAME":
				buf.add("$fld(this, " + jsStr(strings[n.ints[1]]) + ")");
			case "FSTATIC":
				var t = types[n.ints[0]], m = strings[n.ints[1]];
				// A neutral-static type's statics live on the host (haxe.Serializer.USE_CACHE must reach the
				// real class the shim reads), never in the module's SV.
				if (isNeutralStatic(t)) {
					buf.add(item("$host.getStatic(" + jsStr(t) + ", " + jsStr(m) + ")", n.kind));
					return;
				}
				var ref = "$gs(" + jsStr(t + "." + m) + ", " + jsStr(t) + ", " + jsStr(m) + ")";
				buf.add(scriptStaticVars.exists(t + "." + m) ? ref : item(ref, n.kind));
			case "CREATEENUM":
				emitEnumCtor(n, n.kids, false);
			case "FENUM":
				emitEnumCtor(n, [], true);
			case "ENUMI":
				// Extract constructor parameter ints[1] from an enum value.
				buf.add("$pr(" + render(n.kids[0]) + ", " + n.ints[1] + ")");
			case "CALLMEMBER":
				// Gencpp emits the enum runtime index as CALLMEMBER ::hx::EnumBase.__Index; on our enum
				// representation that is the stored index, not a method.
				if (strings[n.ints[1]] == "__Index") {
					buf.add("$ix(" + render(n.kids[0]) + ")");
					return;
				}
				var call = "$mem(" + render(n.kids[0]) + ", " + jsStr(strings[n.ints[1]]) + ", " + argArray(n.kids, 1) + ")";
				buf.add(typer.classes.exists(typer.typeName(n.ints[0])) ? call : item(call, n.kind));
			case "CALLTHIS":
				buf.add("$mem(this, " + jsStr(strings[n.ints[1]]) + ", ");
				emitArgArray(n.kids, 0);
				buf.add(")");
			case "CALLSUPER":
				if (!typer.classes.exists(types[n.ints[0]])) {
					// The host's exception answers for the one host class a script class may extend
					buf.add(item("$host.callMember(this.__err, " + jsStr(strings[n.ints[1]]) + ", " + argArray(n.kids, 0) + ")", n.kind));
					return;
				}
				// Non-virtual call to a named super method: reach it off the super prototype.
				buf.add("SC[" + jsStr(types[n.ints[0]]) + "].prototype[" + jsStr(strings[n.ints[1]])
					+ "].apply(this, ");
				emitArgArray(n.kids, 0);
				buf.add(")");
			case "CALLSUPERNEW" if (!typer.classes.exists(types[n.ints[0]])):
				buf.add("(this.__err = $host.newError(" + argArray(n.kids, 0) + "))");
			case "CALLSUPERNEW":
				buf.add("SC[" + jsStr(types[n.ints[0]]) + "].prototype.__ctor.apply(this, ");
				emitArgArray(n.kids, 0);
				buf.add(")");
			case "CALL":
				emitExpr(n.kids[0]);
				buf.add("(");
				for (i in 1...n.kids.length) {
					if (i > 1) buf.add(", ");
					emitExpr(n.kids[i]);
				}
				buf.add(")");
			case "FUN":
				emitFun(n);
			case "IFELSE":
				buf.add("(" + as(n.kids[0], KBool) + " ? " + as(n.kids[1], n.kind) + " : " + as(n.kids[2], n.kind) + ")");
			case "ISNULL":
				buf.add("(");
				emitExpr(n.kids[0]);
				buf.add(" == null)");
			case "NOTNULL":
				buf.add("(");
				emitExpr(n.kids[0]);
				buf.add(" != null)");
			case "CASTINT": buf.add(as(n.kids[0], KInt));
			case "CASTBOOL": buf.add(as(n.kids[0], KBool));
			case "CAST", "TOINTERFACE", "TOINTERFACEARRAY", "TODATAARRAY", "TODYNARRAY":
				// Identity coercions on a dynamic heap.
				emitExpr(n.kids[0]);
			case "TCAST":
				// A checked `cast(e, T)`, with the interpreter's rules (HostCore.testsCast)
				var e = render(n.kids[0]);
				var to = castTo(typer.typeKind(n.ints[0]), e, n.kids[0].kind);
				buf.add(to != null ? to : "$host.castTo(" + e + ", " + jsStr(typer.typeName(n.ints[0])) + ")");
			case "CALLGLOBAL":
				var name = strings[n.ints[0]];
				if (!hxia.Globals.has(name, n.kids.length))
					throw new LowerError("the global function '" + name + "' is not one a script can call here");
				buf.add("$host.global(" + jsStr(name) + ", [" + [for (i in 0...n.kids.length) i == 0 ? render(n.kids[i]) : as(n.kids[i], hxia.Globals.argKind(name, i))].join(", ") + "])");
			case _:
				throw new LowerError("op '" + n.op + "' not lowered yet");
		}
	}

	// js text of a node where a value of a kind is wanted
	function as(n:OpNode, k:Kind):String {
		if (n.op == "NULL")
			return zero(k);
		return conv(render(n), n.kind, k);
	}

	// A captured local is block scoped, so each turn of a loop has its own as on hxcpp
	static function declare(n:OpNode):String
		return (n.ints[2] != 0 ? "let L" : "var L") + n.ints[1] + " = ";

	function emitSet(n:OpNode):Void {
		var lv = n.kids[0];
		// A store the cppia inlined from Bytes.set is `<recv>.b[i] = v`; $bset masks it to
		// 0..255 when the receiver is a byte buffer (the interpreter's ARRAYI-store rule).
		if (lv.op == "ARRAYI") {
			var ak = lv.kids[0];
			if ((ak.op == "FLINK" || ak.op == "FNAME") && strings[ak.ints[1]] == "b") {
				buf.add("$bset(" + render(ak.kids[0]) + ", " + as(lv.kids[1], KInt) + ", " + as(n.kids[1], lv.kind) + ")");
				return;
			}
		}
		buf.add(place(lv, false).write(as(n.kids[1], lv.kind)));
	}

	// SWITCH ints=[caseCount, hasDefault, then nValues per case]; kids=[cond, per case: values...,
	// body, then the default body]. Lowered as an if/else chain rather than a JS `switch`, because
	// Haxe compares case values with `==` (JS `switch` uses `===`) and the values are expressions,
	// not constants. An if/else chain also keeps return/break/continue in the enclosing function.
	function emitSwitchStmt(n:OpNode):Void {
		var caseCount = n.ints[0];
		var hasDefault = n.ints[1] == 1;
		var tmp = "$s" + (switchDepth++);
		var on = n.kids[0];
		buf.add("{ var " + tmp + " = ");
		emitExpr(n.kids[0]);
		buf.add(";\n");
		var ki = 1;
		for (ci in 0...caseCount) {
			var nv = n.ints[2 + ci];
			buf.add(ci == 0 ? "if (" : "else if (");
			for (vi in 0...nv) {
				if (vi > 0) buf.add(" || ");
				var v = n.kids[ki++];
				buf.add(equality("==", tmp, on.kind, render(v), v.kind, v.op == "NULL"));
			}
			buf.add(") ");
			emitBlockStmt(n.kids[ki++]);
			buf.add("\n");
		}
		if (hasDefault) {
			buf.add(caseCount == 0 ? "" : "else ");
			emitBlockStmt(n.kids[ki++]);
			buf.add("\n");
		}
		buf.add("}");
		switchDepth--;
	}

	// TRY ints=[count, then per catch: nameId, id, captured, type]; kids=[block, catch bodies].
	// The catch clauses are tested in order against the thrown value ($isType) by the interpreter's rules
	// (dispatchCatch); an unmatched value is rethrown so an outer try sees it.
	function emitTry(n:OpNode):Void {
		var count = n.ints[0];
		var ev = "$e" + (switchDepth++);
		var v = "$v" + ev.substr(2);
		var typeOf = (ci:Int) -> hxia.HostCore.typeName(typer.typeName(n.ints[1 + ci * 4 + 3]));
		buf.add("try ");
		emitBlockStmt(n.kids[0]);
		buf.add("\ncatch (" + ev + ") {\nvar " + v + " = $host.raw(" + ev + ");\n");
		var all = false;
		for (ci in 0...count) {
			var type = typeOf(ci);
			var wildcardAfter = false;
			for (cj in (ci + 1)...count)
				if (typeOf(cj) == "Dynamic")
					wildcardAfter = true;
			var isError = "$isType(" + v + ", " + jsStr(EXCEPTION) + ")";
			// A value caught as an exception is wrapped in one, so e.value and e.message work
			var bound = type == EXCEPTION || type == "haxe.ValueException" ? isError + " ? " + v + " : $host.wrapValue(" + v + ")" : v;
			var test = switch (type) {
				case "Dynamic", EXCEPTION: null;
				case "haxe.ValueException": wildcardAfter ? "false" : "!" + isError;
				case _: "$isType(" + v + ", " + jsStr(type) + ")";
			};
			buf.add((ci == 0 ? "" : "else ") + (test == null ? "" : "if (" + test + ") ")
				+ "{ let L" + n.ints[1 + ci * 4 + 1] + " = " + bound + ";\n");
			emitStmt(n.kids[1 + ci]);
			buf.add(";\n}\n");
			if (test == null) {
				all = true;
				break;
			}
		}
		if (!all)
			buf.add(count == 0 ? "throw " + ev + ";\n" : "else throw " + ev + ";\n");
		buf.add("}");
		switchDepth--;
	}

	// The body of a function, a branch or a loop
	inline function emitBody(n:OpNode):Void
		emitBlockStmt(n);

	// Emit a node as a statement, always brace-wrapped so it is a valid if/else or try branch.
	function emitBlockStmt(n:OpNode):Void {
		if (n.op == "BLOCK") {
			emitStmt(n);
		} else {
			buf.add("{ ");
			emitStmt(n);
			buf.add("; }");
		}
	}

	// CREATEENUM/FENUM: ints[0] = enum type, ints[1] = constructor name; kids are the arguments
	// (FENUM has none).
	function emitEnumCtor(n:OpNode, args:Array<OpNode>, isRef:Bool):Void {
		var et = types[n.ints[0]];
		var ctor = strings[n.ints[1]];
		var idx = enumCtorIndex.get(et + "." + ctor);
		if (idx == null) {
			// A host enum (haxe.ds.Option, ValueType, ...)
			buf.add("$host.hostEnum(" + jsStr(et) + ", " + jsStr(ctor) + ", ");
			emitArgArray(args, 0);
			buf.add(", " + isRef + ")");
			return;
		}
		// A parametric constructor REFERENCED as a value (`var c = MyEnum.C`) is a factory function,
		// not the enum value; a no-arg constructor is the constant itself (the interpreter's FENUM).
		if (isRef && enumCtorArity.get(et + "." + ctor) > 0) {
			buf.add("function(){ return $enum(" + jsStr(et) + ", " + idx + ", " + jsStr(ctor)
				+ ", Array.prototype.slice.call(arguments)); }");
			return;
		}
		buf.add("$enum(" + jsStr(et) + ", " + idx + ", " + jsStr(ctor) + ", ");
		emitArgArray(args, 0);
		buf.add(")");
	}

	// Emit `[a, b, c]` from kids starting at `from` (the argument list of a call op).
	function emitArgArray(kids:Array<OpNode>, from:Int):Void
		buf.add(argArray(kids, from));

	function argArray(kids:Array<OpNode>, from:Int):String
		return "[" + [for (i in from...kids.length) render(kids[i])].join(", ") + "]";

	// Somewhere a value is stored, as the js that reads it and the js that writes it. With `twice` both
	// are used: a part that could do something then runs once, in what `once` puts around them.
	function place(lv:OpNode, twice:Bool):Place {
		var k = lv.kind;
		var same = (js:String) -> js;
		function hoisted(names:Array<String>, parts:Array<OpNode>, read:Array<String>->String, write:(Array<String>, String)->String):Place {
			var js = [for (i => p in parts) i == 0 ? render(p) : as(p, KInt)];
			if (!twice || Lambda.foreach(parts, isPure))
				return {read: read(js), write: v -> write(js, v), once: same};
			return {
				read: read(names),
				write: v -> write(names, v),
				once: body -> "((" + names.join(", ") + ") => " + body + ")(" + js.join(", ") + ")"
			};
		}
		return switch (lv.op) {
			case "VAR":
				var ref = "L" + lv.ints[0];
				{read: ref, write: v -> "(" + ref + " = " + v + ")", once: same};
			case "FSTATIC":
				var t = types[lv.ints[0]], m = strings[lv.ints[1]];
				var ref = "SV[" + jsStr(t + "." + m) + "]", of = jsStr(t) + ", " + jsStr(m);
				scriptStaticVars.exists(t + "." + m) && !isNeutralStatic(t)
					? {read: ref, write: v -> "(" + ref + " = " + v + ")", once: same}
					: {read: item("$host.getStatic(" + of + ")", k), write: v -> "$host.setStatic(" + of + ", " + v + ")", once: same};
			case "FTHISINST", "FTHISNAME":
				var ref = "this[" + jsStr(strings[lv.ints[1]]) + "]";
				{read: ref, write: v -> "(" + ref + " = " + v + ")", once: same};
			case "FLINK", "FNAME":
				var name = jsStr(strings[lv.ints[1]]);
				hoisted(["$o"], [lv.kids[0]], p -> item("$fld(" + p[0] + ", " + name + ")", k),
					(p, v) -> "$set(" + p[0] + ", " + name + ", " + v + ")");
			case "ARRAYI":
				hoisted(["$a", "$k"], lv.kids, p -> item(p[0] + "[" + p[1] + "]", k),
					(p, v) -> "(" + p[0] + "[" + p[1] + "] = " + v + ")");
			case _:
				throw new LowerError("lvalue '" + lv.op + "' not lowered yet");
		};
	}

	function emitModify(n:OpNode):Void {
		var lv = n.kids[0], rhs = n.kids[1];
		var op = n.op.substr(0, n.op.length - 1);
		var at = place(lv, true);
		var sum = op == "+" && (lv.kind == KStr || rhs.kind == KStr)
			? "(" + text(at.read, lv.kind) + " + " + text(render(rhs), rhs.kind) + ")"
			: arithmetic(op, at.read, lv.kind, render(rhs), rhs.kind);
		buf.add(at.once(at.write(conv(sum, Kind.resultOf(op, lv.kind, rhs.kind), lv.kind))));
	}

	// The THREE-character ops are the POST forms and the two-character ops are PRE - the same
	// rule the interpreter uses (`post = n.op.length == 3`). Getting this backwards silently
	// off-by-ones every `p++` used for its value, e.g. JsonParser's fastCodeAt(str, pos++).
	function crement(n:OpNode, used:Bool):String {
		var lv = n.kids[0];
		var op = n.op.charAt(0);
		var at = place(lv, true);
		var k = lv.kind == KInt ? KInt : KFloat;
		var step = (was:String) -> conv(arithmetic(op, was, k, "1", KInt), k, lv.kind);
		var was = conv(at.read, lv.kind, k);
		if (!used || n.op.length == 2)
			return at.once(at.write(step(was)));
		// The commonest of them, a loop's `i++`: the old value is one step back, also where the sum wrapped
		if (lv.op == "VAR" && k == KInt && lv.kind == KInt)
			return "(" + at.write(step(was)) + (op == "+" ? " - 1 | 0)" : " + 1 | 0)");
		return at.once("(($x) => (" + at.write(step("$x")) + ", $x))(" + was + ")");
	}

	// A node whose evaluation has no side effect, so it may be emitted twice.
	static function isPure(n:OpNode):Bool {
		return switch (n.op) {
			case "VAR", "THIS", "i", "s", "f", "true", "false", "NULL": true;
			case _: false;
		};
	}

	// Render a node to JS text without disturbing the main buffer. Anchors inside the
	// fragment are discarded; the enclosing statement's anchor covers its line.
	function render(n:OpNode):String {
		var save = buf;
		buf = new MapBuf();
		emitExpr(n);
		var out = buf.toString();
		buf = save;
		return out;
	}

	function emitCallStatic(n:OpNode):Void {
		var typeName = types[n.ints[0]];
		var member = strings[n.ints[1]];
		var key = typeName + "." + member;
		// `x is T` is Std.isOfType(x, CLASSOF T). Resolve it against the compile-time type name, as
		// the interpreter does: a primitive (Int/Float/Bool) has no runtime Class on js, so passing a
		// CLASSOF token to the host would compare against nothing.
		if (key == "Std.isOfType" && n.kids.length == 2 && n.kids[1].op == "CLASSOF") {
			buf.add("$isType(");
			emitExpr(n.kids[0]);
			buf.add(", " + jsStr(hxia.HostCore.typeName(typer.typeName(n.kids[1].ints[0]))) + ")");
			return;
		}
		if (scriptStatics.exists(key)) {
			buf.add("SS[" + jsStr(key) + "](");
			for (i in 0...n.kids.length) {
				if (i > 0) buf.add(", ");
				emitExpr(n.kids[i]);
			}
			buf.add(")");
		} else {
			// Host static: dispatch through the registry seam.
			buf.add(item("$host.callStatic(" + jsStr(typeName) + ", " + jsStr(member) + ", " + argArray(n.kids, 0) + ")", n.kind));
		}
	}

	// A JS string literal for an arbitrary Haxe string (JSON string encoding is valid JS).
	static function jsStr(s:String):String
		return haxe.Json.stringify(s);
}
