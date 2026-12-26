package hxia.cppia;

// What an expression of a cppia module yields. A cppia is well typed: hxcpp's own cppia reads these
// from the same tables and computes an Int sum in 32 bits, a Float one in 64, and so on. A host whose
// values carry no type (js has one number) has to know them too, or `a + b` cannot wrap.
enum abstract Kind(Int) to Int {
	// Any value that may be null: an object, a Dynamic, a Null<Int>
	var Obj = 0;
	var Int = 1;
	var Float = 2;
	var Bool = 3;
	var Str = 4;
	var Void = 5;

	public var isNumber(get, never):Bool;

	inline function get_isNumber():Bool
		return this == 1 || this == 2;

	// The kind of a type by its name in the module's type table
	public static function ofType(t:String):Kind
		return switch (t) {
			case "int" | "Int" | "unsigned char" | "unsigned int" | "short" | "unsigned short" | "char": Int;
			case "Float" | "float" | "double" | "Single": Float;
			case "bool" | "Bool": Bool;
			case "String": Str;
			case "void" | "Void": Void;
			case _: Obj;
		};

	// The kind of an array type's items ("Array.int")
	public static function ofItem(t:String):Kind
		return StringTools.startsWith(t, "Array.") ? ofType(t.substr(6)) : Obj;
}
