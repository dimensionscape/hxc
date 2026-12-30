package hxia.lower;

import hxia.cppia.Kind;

// The js for values of a declared kind. js has one number, so an Int stays one only where the source
// text says so. Shared by both js tiers: the conversions, sums and comparisons here are the answers
// libhxcpp's cppia gives, and hxia.interp.Values gives the interpreter the same ones.
class JsValues {
	// Expects `$std`, a function to print any value with, and a `$host` with `lowInt`
	// and with `badCast`, which throws
	public static final PRELUDE = "
function $f(v){ return typeof v === \"number\" ? v : v == null ? 0 : $host.badCast(\"Float\"); }
function $i(v){ return typeof v === \"number\" ? v | 0 : $int(v); }
function $int(v){ return typeof v === \"string\" || typeof v === \"boolean\" ? v | 0 : v == null ? 0 : $host.lowInt(v); }
function $b(v){ return typeof v === \"boolean\" ? v : $i(v) !== 0; }
function $s(v){ return typeof v === \"string\" ? v : v == null ? null : $str(v); }
function $castInt(v){ return typeof v === \"number\" && (v | 0) === v ? v : v == null ? 0 : $host.badCast(\"Int\"); }
function $castBool(v){ return typeof v === \"boolean\" ? v : v == null ? false : $host.badCast(\"Bool\"); }
function $castText(v){ return typeof v === \"string\" ? v : v == null ? null : $host.badCast(\"String\"); }
function $str(v){ return typeof v === \"string\" ? v : typeof v === \"number\" ? $num(v) : v == null ? \"null\" : $std(v); }
function $num(v){
	if ((v | 0) === v && v !== 0) return \"\" + v;
	const a = Math.abs(v);
	if (a >= 1e-4 && a < 1e15 || a !== a || a === Infinity) return \"\" + v;
	if (a === 0) return 1 / v < 0 ? \"-0\" : \"0\";
	const s = v.toExponential(), at = s.indexOf(\"e\"), e = +s.slice(at + 1);
	return e < -4 || e >= Math.max(15, s.slice(0, at).replace(/[-.]/g, \"\").length) ? s : \"\" + v;
}
function $eq(a, b){ return a === b || (a == null && b == null); }
function $same(a, s){ return a === s || (a == null ? s == null : s != null && typeof a !== \"string\" && $str(a) === s); }
function $ord(a, b){ const t = typeof a; return t === typeof b && (t === \"number\" || t === \"string\"); }
function $lt(a, b){ return $ord(a, b) && a < b; }
function $gt(a, b){ return $ord(a, b) && a > b; }
function $le(a, b){ return $ord(a, b) && a <= b; }
function $ge(a, b){ return $ord(a, b) && a >= b; }
function $add(a, b){
	if (typeof a === \"number\" && typeof b === \"number\") return a + b;
	return $str(a) + $str(b);
}
";

	#if js
	// Called with an error js raised for a member of null, before it becomes hxcpp's words for that
	public static dynamic function onNull(e:Dynamic):Void {}

	// The value a catch sees: what was thrown, out of the exception js carried it in
	public static function raw(e:Dynamic):Dynamic {
		if (Std.isOfType(e, haxe.ValueException))
			return (e : haxe.ValueException).value;
		if (js.Syntax.instanceof(e, js.lib.Error.TypeError) && !Std.isOfType(e, haxe.Exception)) {
			var text:String = e.message;
			var isCall = text.indexOf("not a function") >= 0;
			if (isCall || text.indexOf("of null") >= 0 || text.indexOf("of undefined") >= 0) {
				onNull(e);
				return isCall ? "Null Function" : "Null Object Reference";
			}
		}
		return e;
	}

	// An object read as an Int: an Int64 gives its low half, anything else 0
	public static function lowInt(v:Dynamic):Int
		return haxe.Int64.isInt64(v) ? (v : haxe.Int64).low : 0;
	#end

	// What a var or field of a kind holds before anything is stored in it
	public static function zero(k:Kind):String
		return switch (k) {
			case KInt | KFloat: "0";
			case KBool: "false";
			case _: "null";
		};

	public static function conv(e:String, from:Kind, to:Kind):String {
		if (from == to)
			return e;
		return switch (to) {
			case KInt: from.isNumber || from == KBool ? "(" + e + " | 0)" : "$i(" + e + ")";
			case KFloat: from == KInt ? e : from == KBool ? "(+" + e + ")" : "$f(" + e + ")";
			case KBool: from == KVoid ? e : from.isNumber ? "(" + e + " != 0)" : "$b(" + e + ")";
			case KStr if (from == KObj): "$s(" + e + ")";
			case _: e;
		};
	}

	// A value of a kind as text, where it cannot be null
	public static function text(e:String, k:Kind):String
		return switch (k) {
			case KInt | KBool: e;
			case KFloat: "$num(" + e + ")";
			case KStr: "(" + e + " ?? \"null\")";
			case _: "$str(" + e + ")";
		};

	// A value read from an array or a map: js has undefined where the item is missing
	public static function item(ref:String, k:Kind):String
		return switch (k) {
			case KInt: "(" + ref + " | 0)";
			case KFloat: "(" + ref + " ?? 0)";
			case KBool: "!!" + ref;
			case _: ref;
		};

	// Any sum but a text one, whose parts each tier prints in its own way
	public static function arithmetic(op:String, a:String, ak:Kind, b:String, bk:Kind):String {
		var k = Kind.resultOf(op, ak, bk);
		switch (op) {
			case "+":
				if (k == KObj)
					return "$add(" + a + ", " + b + ")";
				return k == KInt ? "(" + a + " + " + b + " | 0)" : "(" + a + " + " + b + ")";
			case "-", "%":
				if (k == KInt)
					return "(" + a + " " + op + " " + b + " | 0)";
			case "*":
				if (k == KInt)
					return "Math.imul(" + a + ", " + b + ")";
			case "&", "|", "^", "<<", ">>", ">>>":
				var s = "(" + conv(a, ak, KInt) + " " + op + " " + conv(b, bk, KInt);
				return op == ">>>" ? s + " | 0)" : s + ")";
		}
		return "(" + conv(a, ak, ak == KInt ? KInt : KFloat) + " " + op + " " + conv(b, bk, bk == KInt ? KInt : KFloat) + ")";
	}

	public static function order(op:String, a:String, ak:Kind, b:String, bk:Kind):String {
		// Only two numbers or two strings have an order; js would turn anything into a number
		if (ak == KObj || bk == KObj)
			return (switch (op) { case "<": "$lt"; case ">": "$gt"; case "<=": "$le"; case _: "$ge"; }) + "(" + a + ", " + b + ")";
		return "(" + a + " " + op + " " + b + ")";
	}

	// js's == turns a value of one type into another, and === tells undefined from null. A String is
	// compared with a Dynamic as text, as hxcpp does.
	public static function equality(op:String, a:String, ak:Kind, b:String, bk:Kind, withNull:Bool):String {
		if (withNull || (ak != KObj && bk != KObj))
			return "(" + a + " " + op + " " + b + ")";
		var not = op == "!=" ? "!" : "";
		if (ak == KStr)
			return not + "$same(" + b + ", " + a + ")";
		if (bk == KStr)
			return not + "$same(" + a + ", " + b + ")";
		if (ak != KObj || bk != KObj)
			return "(" + a + " " + op + "= " + b + ")";
		return not + "$eq(" + a + ", " + b + ")";
	}

	// The checked cast to a kind, or null when the type is not one
	public static function castTo(to:Kind, e:String, from:Kind):Null<String>
		return switch (to) {
			case KInt: from == KObj || from == KFloat ? "$castInt(" + e + ")" : conv(e, from, KInt);
			case KFloat: conv(e, from, KFloat);
			case KBool: from == KObj ? "$castBool(" + e + ")" : conv(e, from, KBool);
			case KStr: from == KObj ? "$castText(" + e + ")" : e;
			case _: null;
		};
}
