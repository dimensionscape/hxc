package hxia;

import hxia.cppia.Kind;

// The functions that CALLGLOBAL calls by name, of which libhxcpp's cppia has a fixed list (GlobalBuiltin.cpp).
// Lime's typed arrays are inlined into a script as calls of those that read and write the memory of a Bytes.
class Globals {
	static inline final MEMORY = "__hxcpp_memory_";

	public static function kind(name:String):Kind
		return switch (name) {
			case "__hxcpp_memory_get_byte" | "__hxcpp_memory_get_i16" | "__hxcpp_memory_get_ui16" | "__hxcpp_memory_get_i32" | "__hxcpp_memory_get_ui32"
				| "__hxcpp_function_arg_count": KInt;
			case "__hxcpp_memory_get_float" | "__hxcpp_memory_get_double" | "__time_stamp" | "__time_stamp_ms": KFloat;
			case _: StringTools.startsWith(name, MEMORY + "set_") ? KVoid : KObj;
		};

	// What the arguments behind the bytes are taken as
	public static function argKind(name:String, i:Int):Kind
		return i < 2 ? KInt : switch (name) {
			case "__hxcpp_memory_set_float" | "__hxcpp_memory_set_double": KFloat;
			case _: KInt;
		};

	// Whether hxia has it, for so many arguments. Without the bytes it would be the memory that flash.Memory selects
	public static function has(name:String, count:Int):Bool
		return switch (name) {
			case "__time_stamp" | "__time_stamp_ms": count == 0;
			case _:
				var known = ~/^__hxcpp_memory_(get|set)_(byte|u?i16|u?i32|float|double)$/;
				known.match(name) && count == (known.matched(1) == "get" ? 2 : 3);
		};

	public static function call(name:String, args:Array<Dynamic>):Dynamic {
		switch (name) {
			case "__time_stamp": return stamp();
			case "__time_stamp_ms": return stamp() * 1000;
			case _:
		}
		var b:Array<Int> = args[0], at:Int = args[1];
		switch (name) {
			// A char of C++, which has a sign
			case "__hxcpp_memory_get_byte": return b[at] << 24 >> 24;
			case "__hxcpp_memory_get_i16": return getI16(b, at);
			case "__hxcpp_memory_get_ui16": return getUi16(b, at);
			case "__hxcpp_memory_get_i32" | "__hxcpp_memory_get_ui32": return getI32(b, at);
			case "__hxcpp_memory_get_float": return getFloat(b, at);
			case "__hxcpp_memory_get_double": return getDouble(b, at);
			case "__hxcpp_memory_set_byte": b[at] = (args[2] : Int) & 255;
			case "__hxcpp_memory_set_i16" | "__hxcpp_memory_set_ui16": setI16(b, at, args[2]);
			case "__hxcpp_memory_set_i32" | "__hxcpp_memory_set_ui32": setI32(b, at, args[2]);
			case "__hxcpp_memory_set_float": setFloat(b, at, args[2]);
			case "__hxcpp_memory_set_double": setDouble(b, at, args[2]);
			case _: throw "the global function " + name + " is not one a script can call here";
		}
		return null;
	}

	// The low byte comes first, as on every machine a compiled program runs on

	public static function getUi16(b:Array<Int>, at:Int):Int
		return (b[at] & 255) | (b[at + 1] & 255) << 8;

	public static function getI16(b:Array<Int>, at:Int):Int
		return getUi16(b, at) << 16 >> 16;

	public static function getI32(b:Array<Int>, at:Int):Int
		return getUi16(b, at) | getUi16(b, at + 2) << 16;

	public static function getFloat(b:Array<Int>, at:Int):Float
		return haxe.io.FPHelper.i32ToFloat(getI32(b, at));

	public static function getDouble(b:Array<Int>, at:Int):Float
		return haxe.io.FPHelper.i64ToDouble(getI32(b, at), getI32(b, at + 4));

	public static function setI16(b:Array<Int>, at:Int, v:Int):Void {
		b[at] = v & 255;
		b[at + 1] = v >> 8 & 255;
	}

	public static function setI32(b:Array<Int>, at:Int, v:Int):Void {
		setI16(b, at, v);
		setI16(b, at + 2, v >> 16);
	}

	public static function setFloat(b:Array<Int>, at:Int, v:Float):Void
		setI32(b, at, haxe.io.FPHelper.floatToI32(v));

	public static function setDouble(b:Array<Int>, at:Int, v:Float):Void {
		var i = haxe.io.FPHelper.doubleToI64(v);
		setI32(b, at, i.low);
		setI32(b, at + 4, i.high);
	}

	public static function stamp():Float
		return haxe.Timer.stamp();
}
