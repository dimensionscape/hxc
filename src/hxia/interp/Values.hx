package hxia.interp;

import hxia.cppia.Kind;

// Values of a declared kind, for the interpreter: the answers libhxcpp's cppia gives when a Dynamic is
// stored as a number, cast, added or compared. hxia.lower.JsValues writes the same rules as js.
class Values {
	public static function zero(k:Kind):Dynamic
		return switch (k) {
			case KInt: 0;
			case KFloat: 0.0;
			case KBool: false;
			case _: null;
		};

	// A value stored where a kind is declared
	public static function conv(v:Dynamic, k:Kind):Dynamic
		return switch (k) {
			case KInt: int(v);
			case KFloat: float(v);
			case KBool: bool(v);
			case KStr: v == null || Std.isOfType(v, String) ? v : text(v);
			case _: v;
		};

	public static function int(v:Dynamic):Int {
		#if js
		if (js.Syntax.typeof(v) == "number")
			return js.Syntax.code("({0} | 0)", v);
		#else
		if (Std.isOfType(v, Int))
			return v;
		if (Std.isOfType(v, Float))
			return Std.int(v);
		#end
		if (v == null)
			return 0;
		if (Std.isOfType(v, Bool))
			return (v : Bool) ? 1 : 0;
		if (Std.isOfType(v, String)) {
			var n = Std.parseInt(v);
			return n == null ? 0 : n;
		}
		return haxe.Int64.isInt64(v) ? (v : haxe.Int64).low : 0;
	}

	public static function float(v:Dynamic):Float {
		if (Std.isOfType(v, Float))
			return v;
		if (v != null)
			badCast();
		return 0.0;
	}

	public static function bool(v:Dynamic):Bool
		return Std.isOfType(v, Bool) ? v : int(v) != 0;

	// hxcpp's words
	public static function badCast():Dynamic
		throw new hxia.interp.Interp.ScriptThrow("Invalid Cast");

	// Whether a checked cast to a kind lets a value through. Null passes, as that kind's zero.
	public static function fits(v:Dynamic, k:Kind):Bool
		return v == null || switch (k) {
			case KInt: Std.isOfType(v, Int);
			case KFloat: Std.isOfType(v, Float);
			case KBool: Std.isOfType(v, Bool);
			case KStr: Std.isOfType(v, String);
			case _: true;
		};

	// Two numbers add up; any other pair is joined as text
	public static function add(a:Dynamic, b:Dynamic):Dynamic {
		if (Std.isOfType(a, Float) && Std.isOfType(b, Float)) {
			#if !js
			if (Std.isOfType(a, Int) && Std.isOfType(b, Int))
				return (a : Int) + (b : Int);
			#end
			return (a : Float) + (b : Float);
		}
		return text(a) + text(b);
	}

	public static function equal(a:Dynamic, b:Dynamic):Bool
		#if js
		return js.Syntax.strictEq(a, b) || (a == null && b == null);
		#else
		return a == b;
		#end

	// A Dynamic against a String: as text, as hxcpp compares them
	public static function same(a:Dynamic, s:Null<String>):Bool
		return a == null || s == null ? a == null && s == null : text(a) == s;

	// Only two numbers or two strings have an order; any other pair is neither less nor more
	public static function order(op:String, a:Dynamic, b:Dynamic):Bool {
		if (Std.isOfType(a, String) && Std.isOfType(b, String)) {
			var s:String = a, t:String = b;
			return switch (op) { case "<": s < t; case ">": s > t; case "<=": s <= t; case _: s >= t; };
		}
		if (!Std.isOfType(a, Float) || !Std.isOfType(b, Float))
			return false;
		var x:Float = a, y:Float = b;
		return switch (op) { case "<": x < y; case ">": x > y; case "<=": x <= y; case _: x >= y; };
	}

	// What hxcpp prints for any value, whichever host the script runs on
	public static function text(v:Dynamic):String {
		#if js
		return write(v, 0);
		#else
		// A closure of the interpreter's is made with Reflect.makeVarArgs, which hxcpp prints as Object
		return Reflect.isFunction(v) ? "function" : Std.string(v);
		#end
	}

	#if js
	// What a function is as text. A world whose scripts reach the page's own functions tells those by name
	public static dynamic function functionText(f:Dynamic):String
		return "function";

	static function write(v:Dynamic, depth:Int):String {
		if (v == null)
			return "null";
		switch (js.Syntax.typeof(v)) {
			case "string": return v;
			case "number": return number(v);
			case "object":
			case "function": return v.__name__ != null ? v.__name__ : v.__cname != null ? v.__cname : functionText(v);
			case _: return js.Syntax.code("String({0})", v);
		}
		// A value that holds itself would never end
		if (depth > 5)
			return "...";
		if (js.Syntax.code("Array.isArray({0})", v))
			return "[" + [for (x in (v : Array<Dynamic>)) write(x, depth + 1)].join(",") + "]";
		if (v.__ename__ != null || v.__ename != null)
			return v.__ename__ != null ? v.__ename__ : v.__ename;
		if (Reflect.isEnumValue(v)) {
			var ps = Type.enumParameters(v);
			return Type.enumConstructor(v) + (ps.length == 0 ? "" : "(" + [for (p in ps) write(p, depth + 1)].join(",") + ")");
		}
		if (js.Syntax.instanceof(v, Date))
			return (v : Date).toString();
		if (js.Syntax.code("typeof {0}.toString === 'function' && {0}.toString !== Object.prototype.toString", v))
			return v.toString();
		if (v.__cname != null)
			return v.__cname;
		var c = Type.getClass(v);
		if (c != null)
			return Type.getClassName(c);
		return "[" + [for (f in Reflect.fields(v)) f + " => " + write(Reflect.field(v, f), depth + 1)].join(", ") + "]";
	}

	// hxcpp writes a float out in full only as far as its digits go; js goes on to 21 places
	static function number(v:Float):String {
		var a = Math.abs(v), plain:String = js.Syntax.code("(\"\" + {0})", v);
		if (a == 0)
			return 1 / v < 0 ? "-0" : "0";
		if (!(a < 1e-4 || a >= 1e15) || !Math.isFinite(v))
			return plain;
		var s:String = js.Syntax.code("{0}.toExponential()", v);
		var at = s.indexOf("e"), e = Std.parseInt(s.substr(at + 1)), digits = 0;
		for (i in 0...at)
			if (s.charAt(i) != "-" && s.charAt(i) != ".")
				digits++;
		return e < -4 || e >= (digits > 15 ? digits : 15) ? s : plain;
	}
	#end

	// An Int sum in 32 bits, on every host
	public static function ints(op:String, a:Int, b:Int):Int
		return switch (op) {
			case "+": (a : haxe.Int32) + b;
			case "-": (a : haxe.Int32) - b;
			case "*": (a : haxe.Int32) * b;
			case "%": (a % b) | 0;
			case "&": a & b;
			case "|": a | b;
			case "^": a ^ b;
			case "<<": a << b;
			case ">>": a >> b;
			case ">>>": (a >>> b) | 0;
			case _: throw new InterpError("unimplemented binop '" + op + "'");
		};

	public static function floats(op:String, a:Float, b:Float):Float
		return switch (op) {
			case "+": a + b;
			case "-": a - b;
			case "*": a * b;
			case "/": a / b;
			case "%": a % b;
			case _: throw new InterpError("unimplemented binop '" + op + "'");
		};
}
