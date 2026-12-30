package hxia.lower;

import js.Syntax;

// Reflect and Type as C++ answers them, for the scripts of a page (DirectWorld). js has more names on every
// value than C++ has: a plain object answers to `constructor` and `valueOf`, a function to `name` and `call`, a
// number to `toFixed` and to a class of its own. A language made on top of Haxe tells one kind of value from
// another by these answers, so a script gets C++'s. The page's own code keeps Haxe's for js.
class CppReflect {
	static final own:js.lib.Function = Syntax.code("Object.prototype.hasOwnProperty");
	static final base:Dynamic = Syntax.code("Object.prototype");

	// What C++ says a text and a list can do
	static final TEXT = ["charAt", "charCodeAt", "indexOf", "lastIndexOf", "split", "substr", "substring", "toLowerCase", "toUpperCase", "toString"];
	static final LIST = [
		"concat", "contains", "copy", "filter", "indexOf", "insert", "iterator", "join", "keyValueIterator", "lastIndexOf", "map", "pop", "push", "remove", "resize",
		"reverse", "shift", "slice", "sort", "splice", "toString", "unshift"
	];

	// Whether any script class puts a property over a var of the page's class it extends (overrides)
	static var overriding = false;

	// Where Haxe's js keeps a static: a js function has a name and a length of its own
	static inline function staticName(name:String):String
		return name == "name" || name == "length" ? "$" + name : name;

	static inline function isClass(f:Dynamic):Bool
		return f.__name__ != null;

	// What js or Haxe's js puts on every class and C++ does not have
	static function isHidden(name:String):Bool
		return switch (name) {
			case "prototype" | "caller" | "arguments" | "name" | "length" | "__super__" | "__interfaces__" | "__properties__" | "__isInterface__" | "__id__"
				| "hx__closures__" | "__name__" | "__class__": true;
			case _: false;
		};

	// An object of a class says no to every name, as in C++
	public static function hasField(o:Dynamic, field:String):Bool {
		if (o == null)
			return false;
		return switch (Syntax.typeof(o)) {
			case "object":
				(Syntax.code("{0}.call({1}, {2})", own, o, field) : Bool) && field != "__id__" && field != "hx__closures__" && o.__class__ == null
					&& !(Syntax.code("Array.isArray({0})", o) : Bool);
			case "function": isClass(o) && (field == "name" || field == "length" || !isHidden(field)) && (Syntax.code("{0}.call({1}, {2})", own, o, staticName(field)) : Bool);
			case _: false;
		};
	}

	public static function field(o:Dynamic, field:String):Dynamic {
		if (o == null)
			return null;
		switch (Syntax.typeof(o)) {
			case "object":
				if (overriding && (howOverridden(o, field) & 1) != 0)
					return Syntax.code("{0}[{1}]()", o, "get_" + field);
				var v:Dynamic = Syntax.field(o, field);
				if (v == null && (Syntax.code("Array.isArray({0})", o) : Bool))
					return LIST.indexOf(field) >= 0 ? native(o, field) : null;
				if (Syntax.typeof(v) != "function")
					return field == "__proto__" && !(Syntax.code("{0}.call({1}, {2})", own, o, field) : Bool) ? null : v;
				if (Syntax.code("{0}.call({1}, {2})", own, o, field))
					return v;
				if (Syntax.code("Array.isArray({0})", o))
					return LIST.indexOf(field) >= 0 ? native(o, field) : null;
				// Neither the class of an object nor what every js object can do
				if (field == "constructor" || isClass(v) || v == Syntax.field(base, field))
					return null;
				return bind(o, v);
			case "string":
				return field == "length" ? o.length : TEXT.indexOf(field) >= 0 ? native(o, field) : null;
			case "function":
				return hasField(o, field) ? hxia.HostCore.listed(Syntax.field(o, staticName(field))) : null;
			case _:
				return null;
		}
	}

	public static function setField(o:Dynamic, field:String, value:Dynamic):Void {
		if (o == null)
			return;
		if (overriding && (howOverridden(o, field) & 2) != 0)
			Syntax.code("{0}[{1}]({2})", o, "set_" + field, value);
		else if (field == "__proto__")
			Syntax.code("Object.defineProperty({0}, {1}, {value: {2}, writable: true, enumerable: true, configurable: true})", o, field, value);
		else {
			if (Syntax.typeof(o) == "object" && (Syntax.code("{0}[{1}] !== undefined", o, order) || (isNumber(field) && o.__class__ == null)))
				note(o, field);
			Syntax.code("{0}[{1}] = {2}", o, Syntax.typeof(o) == "function" ? staticName(field) : field, value);
		}
	}

	// ---- the order of an object's fields. C++ gives them as they were added, js puts every whole number before
	// the other names and sorts them. So an object that gets such a name keeps its names in a Set beside them,
	// from the first one on. A name that is written in the code itself (o.name = 1) is not put there, and comes last
	static final order:Dynamic = Syntax.code("Symbol(\"order\")");

	static function isNumber(name:String):Bool {
		var c = StringTools.fastCodeAt(name, 0);
		return c >= "0".code && c <= "9".code && (name.length == 1 || (c != "0".code && Syntax.code("/^\\d+$/.test({0})", name)));
	}

	static function note(o:Dynamic, name:String):Void {
		if (Syntax.code("{0}.call({1}, {2})", own, o, name))
			return;
		if (Syntax.code("{0}[{1}] === undefined", o, order))
			Syntax.code("{0}[{1}] = new Set({2})", o, order, Reflect.fields(o));
		Syntax.code("{0}[{1}].add({2})", o, order, name);
	}

	static function inOrder(o:Dynamic, names:Array<String>):Array<String> {
		if (o == null || Syntax.code("{0}[{1}] === undefined", o, order))
			return names;
		return Syntax.code("[...new Set([...{0}[{1}]].filter(n => {2}.call({0}, n)).concat({3}))]", o, order, own, names);
	}

	// An object as a script writes it out, with a number among its names
	public static function object(names:Array<String>, values:Array<Dynamic>):Dynamic {
		var made:Dynamic = {};
		for (i in 0...names.length)
			setField(made, names[i], values[i]);
		return made;
	}

	// The page's own code asks for the names as well, such as what writes an object as JSON
	public static function keepOrder():Void {
		var page:Dynamic = Reflect, was:Dynamic->Array<String> = page.fields;
		page.fields = function(o:Dynamic) return inOrder(o, was(o));
	}

	public static function getProperty(o:Dynamic, field:String):Dynamic {
		if (o == null)
			return null;
		var props:Dynamic = o.__properties__;
		var getter:String = props == null ? null : Syntax.field(props, "get_" + field);
		return getter != null ? Syntax.code("{0}[{1}]()", o, getter) : CppReflect.field(o, field);
	}

	public static function setProperty(o:Dynamic, field:String, value:Dynamic):Void {
		if (o == null)
			return;
		var props:Dynamic = o.__properties__;
		var setter:String = props == null ? null : Syntax.field(props, "set_" + field);
		if (setter != null)
			Syntax.code("{0}[{1}]({2})", o, setter, value);
		else
			setField(o, field, value);
	}

	public static function callMethod(o:Dynamic, func:Dynamic, args:Array<Dynamic>):Dynamic {
		if (Syntax.typeof(func) == "string") {
			if (o == null)
				throw "Invalid object";
			func = field(o, func);
		}
		if (func == null)
			throw "Null Function Pointer";
		return Syntax.code("{0}.apply({1}, {2})", func, o, hxia.HostCore.spread(func, args));
	}

	public static function fields(o:Dynamic):Array<String> {
		if (o == null || Syntax.typeof(o) != "object" || (Syntax.code("Array.isArray({0})", o) : Bool))
			return [];
		var names = Reflect.fields(o);
		// C++ counts an object's properties in
		if (o.__class__ != null && o.__properties__ != null)
			Syntax.code("for (const p in {0}.__properties__) { const n = p.slice(4); if (!{1}.includes(n)) {1}.push(n); }", o, names);
		return names;
	}

	public static function isFunction(f:Dynamic):Bool
		return Syntax.typeof(f) == "function" && !isClass(f);

	public static function compare(a:Dynamic, b:Dynamic):Int
		return a == b ? 0 : a > b ? 1 : -1;

	// A method of a list is made anew each time it is read, so two of them are told by what they are of
	public static function compareMethods(a:Dynamic, b:Dynamic):Bool
		return a == b || (isFunction(a) && isFunction(b) && a.scope != null && a.scope == b.scope && a.method == b.method && !Std.isOfType(a.scope, String));

	public static function isObject(v:Dynamic):Bool {
		if (v == null)
			return false;
		return switch (Syntax.typeof(v)) {
			case "string": true;
			case "object": v.__enum__ == null;
			case "function": isClass(v);
			case _: false;
		};
	}

	public static function isEnumValue(v:Dynamic):Bool
		return v != null && Syntax.typeof(v) == "object" && v.__enum__ != null;

	public static function deleteField(o:Dynamic, field:String):Bool {
		if (!hasField(o, field))
			return false;
		Syntax.delete(o, field);
		if (Syntax.code("{0}[{1}] !== undefined", o, order))
			Syntax.code("{0}[{1}].delete({2})", o, order, field);
		return true;
	}

	public static function copy(o:Dynamic):Dynamic {
		if (o == null || Syntax.typeof(o) == "string")
			return o;
		if (Syntax.code("Array.isArray({0})", o))
			return o.slice();
		var made:Dynamic = {};
		for (name in fields(o))
			setField(made, name, field(o, name));
		return made;
	}

	public static function makeVarArgs(f:Array<Dynamic>->Dynamic):Dynamic {
		var made:Dynamic = Reflect.makeVarArgs(f);
		made.__count__ = -1;
		return made;
	}

	// ---- what the translated code asks of these by itself

	// A script's property of the name of a var that the page's own class holds. In C++ they are two things: the
	// page's code goes on with its var, and whoever asks by the name alone gets the property. how is 1 when it
	// reads and 2 when it writes, or both
	public static function overrides(proto:Dynamic, name:String, how:Int):Void {
		overriding = true;
		var all:Dynamic = Syntax.code("Object.assign({}, {0}.__overrides__)", proto);
		Syntax.code("{0}[{1}] |= {2}", all, name, how);
		Syntax.code("Object.defineProperty({0}, {1}, {value: {2}, configurable: true})", proto, "__overrides__", all);
	}

	static inline function howOverridden(o:Dynamic, field:String):Int
		return o.__overrides__ == null ? 0 : Syntax.code("({0}[{1}] | 0)", o.__overrides__, field);

	// A method and the object it was read from. The page's own $bind keeps them in the same place, so a method
	// bound by either side is one closure
	public static function bind(o:Dynamic, method:Dynamic):Dynamic {
		if (method.__rest__ != null) {
			var f = bind(o, hxia.HostCore.listed(method));
			f.method = method;
			return f;
		}
		if (method.__id__ == null)
			method.__id__ = Syntax.code("$global.$haxeUID++");
		var kept:Dynamic = o.hx__closures__;
		if (kept == null)
			kept = o.hx__closures__ = {};
		var f:Dynamic = Syntax.field(kept, method.__id__);
		if (f == null) {
			f = method.bind(o);
			f.scope = o;
			f.method = method;
			Syntax.code("{0}[{1}] = {2}", kept, method.__id__, f);
		}
		return f;
	}

	// The page's own static functions with their names, found when the first is asked for
	static var statics:js.lib.Map<Dynamic, String>;

	// A function as text: one of the page's is its name, as in C++, and one of a script's `function`. By this a
	// language's runtime tells whose it is
	public static function textOf(f:Dynamic):String {
		if (f.__of__ != null)
			f = f.__of__;
		if (f._hx_name != null)
			return "#function(" + f._hx_name + ")";
		if (f.__count__ == -1)
			return "Object";
		if (Syntax.typeof(f.method) == "string")
			return f.method;
		if (Syntax.typeof(f.method) == "function") {
			var at:Dynamic = Syntax.code("Object.getPrototypeOf({0})", f.scope);
			while (at != null) {
				var name:String = Syntax.code("Object.getOwnPropertyNames({0}).find(n => { const d = Object.getOwnPropertyDescriptor({0}, n); return d.value === {1}; })", at, f.method);
				if (name != null)
					return DirectWorld.isScript(at.__class__) ? "function" : name;
				at = Syntax.code("Object.getPrototypeOf({0})", at);
			}
			return "function";
		}
		if (statics == null) {
			statics = new js.lib.Map();
			DirectWorld.eachPageClass(function(c) for (name in getOwn(c)) {
				var v:Dynamic = Syntax.field(c, name);
				if (Syntax.typeof(v) == "function" && v.__name__ == null && !statics.has(v))
					statics.set(v, name);
			});
		}
		var name = statics.get(f);
		return name == null ? "function" : name;
	}

	static inline function getOwn(c:Dynamic):Array<String>
		return Syntax.code("Object.getOwnPropertyNames({0})", c);

	// A method of a text or a list, which answers to Haxe's name for it
	public static function native(o:Dynamic, name:String):Dynamic {
		var f:Dynamic = Syntax.code("function() { return {0}({1}, {2}, Array.prototype.slice.call(arguments)); }", call, o, name);
		f.scope = o;
		f.method = name;
		return f;
	}

	// The module's $dyn, which knows Haxe's names. Set by the module when it is linked
	public static dynamic function call(o:Dynamic, name:String, args:Array<Dynamic>):Dynamic
		return null;
}

class CppType {
	public static function getClass(o:Dynamic):Dynamic
		return switch (Syntax.typeof(o)) {
			case "string": String;
			case "object" if (o != null): @:privateAccess js.Boot.getClass(o);
			case _: null;
		};

	public static function getEnum(o:Dynamic):Dynamic
		return Type.getEnum(o);

	public static function getSuperClass(c:Dynamic):Dynamic
		return Type.getSuperClass(c);

	public static function getClassName(c:Dynamic):String
		return c == null ? null : Type.getClassName(c);

	public static function getEnumName(e:Dynamic):String
		return Type.getEnumName(e);

	public static function resolveClass(name:String):Dynamic
		return DirectWorld.named(name);

	public static function resolveEnum(name:String):Dynamic
		return Type.resolveEnum(name);

	public static function createInstance(c:Dynamic, args:Array<Dynamic>):Dynamic {
		if (c == null)
			return null;
		// js would make an object of these, which is no text and no list
		if (c == String)
			return args[0];
		return c == Array ? [] : Type.createInstance(c, hxia.HostCore.spread(c, args));
	}

	public static function createEmptyInstance(c:Dynamic):Dynamic
		return c == String ? "" : c == Array ? [] : Type.createEmptyInstance(c);

	public static function createEnum(e:Dynamic, constr:String, ?params:Array<Dynamic>):Dynamic
		return Type.createEnum(e, constr, params);

	public static function createEnumIndex(e:Dynamic, index:Int, ?params:Array<Dynamic>):Dynamic
		return Type.createEnumIndex(e, index, params);

	// A class of the page keeps its methods in js and its vars nowhere, but the page's signatures name them
	public static function getInstanceFields(c:Dynamic):Array<String> {
		var names = Type.getInstanceFields(c), at = c;
		while (at != null) {
			for (name in DirectWorld.varsOf(Type.getClassName(at)))
				if (names.indexOf(name) < 0)
					names.push(name);
			at = Type.getSuperClass(at);
		}
		names.remove("constructor");
		return names;
	}

	public static function getClassFields(c:Dynamic):Array<String>
		return [for (name in Type.getClassFields(c)) if (name != "hx__closures__" && name != "__isInterface__" && name != "__id__") name == "$name" || name == "$length" ? name.substr(1) : name];

	public static function getEnumConstructs(e:Dynamic):Array<String>
		return Type.getEnumConstructs(e);

	public static function typeof(v:Dynamic):Type.ValueType
		return Type.typeof(v);

	public static function enumEq(a:Dynamic, b:Dynamic):Bool
		return Type.enumEq(a, b);

	public static function enumConstructor(e:Dynamic):String
		return Type.enumConstructor(e);

	public static function enumParameters(e:Dynamic):Array<Dynamic>
		return Type.enumParameters(e);

	public static function enumIndex(e:Dynamic):Int
		return Type.enumIndex(e);

	public static function allEnums(e:Dynamic):Array<Dynamic>
		return Type.allEnums(e);
}

// hxcpp.FunctionArgs, by which a language whose calls drop what is too much asks how many parameters a function has
class CppFunctionArgs {
	// Of what a list and a text can do, all that have any
	static final OWN = [
		"concat" => 1, "contains" => 1, "filter" => 1, "indexOf" => 2, "insert" => 2, "join" => 1, "lastIndexOf" => 2, "map" => 1, "push" => 1, "remove" => 1,
		"resize" => 1, "slice" => 2, "sort" => 1, "splice" => 2, "unshift" => 1, "charAt" => 1, "charCodeAt" => 1, "split" => 1, "substr" => 2, "substring" => 2
	];

	public static function count(f:Dynamic):Int {
		if (Syntax.typeof(f) != "function" || f.__name__ != null)
			return -1;
		if (f.__of__ != null)
			f = f.__of__;
		if (f.__rest__ != null)
			return f.__rest__ + 1;
		if (f.__count__ != null)
			return f.__count__;
		var method:Dynamic = f.method;
		return switch (Syntax.typeof(method)) {
			case "string": OWN.exists(method) ? OWN.get(method) : 0;
			case "function": count(method);
			case _: f.length;
		};
	}
}
