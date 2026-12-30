package hxia.lower;

import hxia.cppia.Kind;
import hxia.cppia.OpTree;
import hxia.lower.JsDirect.DirectHost;

// The page as JsDirect's code sees it, and the module as the embedding API sees it. A script class is
// a class of the page here, so most answers are Haxe's own Type and Reflect.
@:access(js.Boot)
class DirectWorld implements DirectHost implements hxia.ScriptWorld {
	static final signatures = new HostSignatures(["StringBuf" => "hxia.lower.CppStringBuf", "haxe.io.BytesBuffer" => "hxia.lower.CppBytesBuffer"]);
	static var classes(get, never):haxe.DynamicAccess<Dynamic>;
	static var enums(get, never):haxe.DynamicAccess<Dynamic>;

	static inline function get_classes():haxe.DynamicAccess<Dynamic>
		return js.Syntax.code("$hxClasses");

	static inline function get_enums():haxe.DynamicAccess<Dynamic>
		return js.Syntax.code("$hxEnums");

	// The classes of every module, which a script finds by their names before the page's own
	static final scripts:Map<String, Dynamic> = new Map();

	final own:Map<String, Dynamic> = new Map();
	final ownEnums:Map<String, Dynamic> = new Map();
	var code:{boot:Void->Void, main:Void->Void};

	public function new() {}

	// ---- linking

	// The js a module became, for a host that wants to read it
	public static dynamic function onSource(source:String):Void {}

	public function link(source:String, tree:ModuleTree, strings:Array<String>):Void {
		onSource(source);
		var global:Dynamic = js.Lib.global;
		// The page's own counter behind $bind, so a method bound by either side is one closure
		js.Syntax.code("{0}.$haxeUID |= 0", global);
		takeLists();
		// C++ has a class with a name for each of these, js a nameless object
		for (t in (["Int" => Int, "Float" => Float, "Bool" => Bool, "Dynamic" => Dynamic, "Class" => Class, "Enum" => Enum] : Map<String, Dynamic>).keyValueIterator())
			t.value.__name__ = t.key;
		for (r in tree.resources)
			resource(strings[r.nameId], r.data);
		// Called by another name, eval runs the source on its own: its names are found faster so
		code = (js.Syntax.code("(0, eval)({0})", source) : Dynamic)(this, hxia.interp.Values.text, global);
	}

	// A script's own resources join the page's, as hxcpp's cppia adds them to the host's
	@:access(haxe.Resource)
	static function resource(name:String, data:haxe.io.Bytes):Void {
		var all:Array<Dynamic> = cast haxe.Resource.content;
		if (all == null)
			haxe.Resource.content = cast all = [];
		all.push({name: name, data: haxe.crypto.Base64.encode(data)});
	}

	public function boot():Void
		code.boot();

	public function main():Void
		code.main();

	public function field(type:String, name:String):Kind
		return signatures.field(type, name);

	public function result(type:String, name:String):Kind
		return signatures.result(type, name);

	public function has(type:String, name:String):Bool {
		if (signatures.has(type, name))
			return true;
		var c = hostClass(type);
		return c != null && c.prototype != null && js.Syntax.code("({0} in {1})", name, c.prototype);
	}

	static var listsTaken = false;

	// A function of the page that takes any number of arguments is given them one by one in js, and by a script as
	// one list, as in C++. The page has no call of its own that gives one of them a single list
	static function takeLists():Void {
		if (listsTaken)
			return;
		listsTaken = true;
		CppReflect.keepOrder();
		hxia.interp.Values.functionText = hxia.lower.CppReflect.textOf;
		var text:Dynamic = js.Syntax.field(js.Boot, "__string_rec");
		js.Syntax.code("{0}.__string_rec = function(v, s) { return typeof v === \"function\" && !v.__name__ && !v.__ename__ ? {1}(v) : {2}(v, s); }", js.Boot,
			hxia.lower.CppReflect.textOf, text);
		for (line in haxe.Resource.getString("hxia.rest").split("\n")) {
			var parts = line.split(";"), c:Dynamic = parts.length < 4 ? null : pageClass(parts[0]);
			if (c == null)
				continue;
			var on:Dynamic = parts[1] == "!" ? c : c.prototype;
			if (js.Syntax.field(on, parts[2]) != null)
				takeList(on, parts[2], Std.parseInt(parts[3]));
		}
	}

	static function takeList(on:Dynamic, name:String, before:Int):Void {
		var f:Dynamic = js.Syntax.field(on, name);
		js.Syntax.code("{0}[{1}] = function(...given) { return {2}.apply(this, given.length === {3} + 1 && Array.isArray(given[{3}]) ? given.slice(0, {3}).concat(given[{3}]) : given); }",
			on, name, f, before);
		js.Syntax.code("{0}[{1}].__count__ = {2} + 1", on, name, before);
	}

	// A class by its name, as Type.resolveClass finds it for a script
	public static function named(name:String):Dynamic {
		if (name == null)
			return null;
		var c = scripts.get(name);
		return c != null ? c : name.charAt(0) == "$" ? null : pageClass(name);
	}

	public function hasVar(type:String, name:String):Bool
		return signatures.hasVar(type, name);

	public static function isScript(c:Dynamic):Bool
		return c != null && scripts.get(c.__name__) == c;

	public static function eachPageClass(work:Dynamic->Void):Void {
		for (c in classes)
			if (c != null && !isScript(c))
				work(c);
		// Haxe's js has these under its own names
		work(Math);
		work(Std);
		work(StringTools);
	}

	// The vars of an object of a page's class, which js does not list
	public static function varsOf(name:String):Array<String>
		return signatures.vars(name);

	public function hostClass(name:String):Dynamic
		return pageClass(name);

	static function pageClass(name:String):Dynamic {
		return switch (name) {
			case "Type": hxia.lower.CppReflect.CppType;
			case "Reflect": hxia.lower.CppReflect;
			case "hxcpp.FunctionArgs": hxia.lower.CppReflect.CppFunctionArgs;
			case "Int": (Int : Dynamic);
			case "Float": (Float : Dynamic);
			case "Bool": (Bool : Dynamic);
			case "Dynamic": (Dynamic : Dynamic);
			case "Class": (Class : Dynamic);
			case "Enum": (Enum : Dynamic);
			case "Math": js.Syntax.code("Math");
			case "StringBuf": hxia.lower.CppStd.CppStringBuf;
			case "haxe.io.BytesBuffer": hxia.lower.CppStd.CppBytesBuffer;
			case "Sys" if (!classes.exists(name)): hxia.lower.CppStd.WebSys;
			case "sys.io.File" if (!classes.exists(name)): hxia.lower.CppStd.WebFile;
			case "$bytes": hxia.lower.CppStd.CppBytes;
			case "$globals": hxia.Globals;
			case _:
				var c = classes.get(name);
				if (c == null && StringTools.endsWith(name, "_Impl_"))
					c = abstractClass(name);
				if (c == null)
					for (one in PER_TYPE)
						if (StringTools.startsWith(name, one + "_"))
							c = classes.get(one);
				c;
		};
	}

	// Classes the desktop's engine has once for each type they are used with, as Promise_String, and a page
	// has once for all
	static final PER_TYPE = ["lime.app.Promise", "openfl.display.ShaderInput", "openfl.display.ShaderParameter"];

	static final isPath = ~/^[A-Za-z_][A-Za-z0-9_]*(\.[A-Za-z_][A-Za-z0-9_]*)*$/;

	// The statics of an abstract are in an object Haxe registers nowhere. It is a variable of the
	// page's program, which eval, called by its own name, still sees.
	static function abstractClass(name:String):Dynamic {
		if (!isPath.match(name))
			return null;
		// "haxe._Int64.Int64_Impl_" is written as the abstract itself, haxe_Int64
		var path = name.substr(0, name.length - 6).split(".");
		if (path.length > 1 && StringTools.startsWith(path[path.length - 2], "_"))
			path.splice(path.length - 2, 1);
		var id = [for (p in path) StringTools.replace(p, "_", "_$")].join("_");
		return js.Syntax.code("eval({0})", "typeof " + id + " === 'undefined' ? null : " + id);
	}

	public function hostEnum(name:String):Dynamic
		return enums.get(name);

	// Whether a missing member's class is there
	public function knowsOwner(member:String):Bool {
		var type = member.substr(0, member.lastIndexOf("."));
		return type == "String" || own.exists(type) || hostClass(type) != null || hostEnum(type) != null;
	}

	// ---- what the translated code calls

	public function newClass(name:String, c:Dynamic, sup:Dynamic, isInterface:Bool):Void {
		if (sup != null) {
			c.__super__ = sup;
			c.prototype = js.Syntax.code("Object.create({0}.prototype)", sup);
		}
		js.Syntax.code("Object.defineProperty({0}, 'constructor', {value: {1}, writable: true, configurable: true})", c.prototype, c);
		c.__name__ = name;
		if (isInterface)
			c.__isInterface__ = true;
		c.prototype.__class__ = c;
		own.set(name, c);
		scripts.set(name, c);
		// The page's own class of that name stays the one its code finds
		if (!classes.exists(name))
			classes.set(name, c);
	}

	public function enumType(name:String):Dynamic {
		var e = {__ename__: name, __constructs__: null};
		ownEnums.set(name, e);
		enums.set(name, e);
		return e;
	}

	// Shared by every enum value as its toString
	public final enumText:Dynamic = js.Syntax.code("function(){ return {0}(this, ''); }", js.Boot.__string_rec);

	public function enumParam(v:Dynamic, i:Int):Dynamic {
		var ctor:Dynamic = enums.get(v.__enum__).__constructs__[v._hx_index];
		return js.Syntax.code("{0}[{1}.__params__[{2}]]", v, ctor, i);
	}

	public function dateOf(text:String):Date
		return Date.fromString(text);

	public function isOf(v:Dynamic, t:Dynamic):Bool
		return Std.isOfType(v, t);

	public function checkCast(v:Dynamic, t:Dynamic):Dynamic {
		if (Std.isOfType(v, t))
			return v;
		return badCast();
	}

	// hxcpp's words. Its cppia refuses null too, where a compiled cast gives null back
	public function badCast(?to:String):Dynamic
		throw "Invalid Cast";

	public function lowInt(v:Dynamic):Int
		return JsValues.lowInt(v);

	public function int64(v:Dynamic):Dynamic
		return Std.isOfType(v, Float) ? haxe.Int64.ofInt(v) : v;

	public function raw(e:Dynamic):Dynamic
		return JsValues.raw(e);

	public function stringIterator(s:String):Dynamic
		return new haxe.iterators.StringIterator(s);

	public function stringPairs(s:String):Dynamic
		return new haxe.iterators.StringKeyValueIterator(s);

	public function arrayIterator(a:Array<Dynamic>):Dynamic
		return new haxe.iterators.ArrayIterator(a);

	public function arrayPairs(a:Array<Dynamic>):Dynamic
		return new haxe.iterators.ArrayKeyValueIterator(a);

	// ---- hxia.ScriptWorld

	public function isInstance(v:Dynamic):Bool {
		var c = Type.getClass(v);
		return c != null && own.get(Type.getClassName(c)) == c;
	}

	public function instanceClassName(v:Dynamic):String
		return Type.getClassName(Type.getClass(v));

	public function instanceFieldNames(v:Dynamic):Array<String>
		return Reflect.fields(v);

	public function getInstanceField(v:Dynamic, name:String):Dynamic
		return Reflect.field(v, name);

	public function setInstanceField(v:Dynamic, name:String, value:Dynamic):Void
		Reflect.setField(v, name, value);

	public function hasClass(name:String):Bool
		return own.exists(name);

	public function createEmpty(name:String):Dynamic
		return Type.createEmptyInstance(own.get(name));

	public function createDefaulted(name:String):Dynamic
		return Type.createEmptyInstance(own.get(name));

	public function createInstance(name:String, args:Array<Dynamic>):Dynamic
		return Type.createInstance(own.get(name), args);

	public function isEnumVal(v:Dynamic):Bool
		return Reflect.isEnumValue(v);

	public function enumTypeName(v:Dynamic):String
		return Type.getEnumName(Type.getEnum(v));

	public function enumIndex(v:Dynamic):Int
		return Type.enumIndex(v);

	public function enumCtor(v:Dynamic):String
		return Type.enumConstructor(v);

	public function enumParams(v:Dynamic):Array<Dynamic>
		return Type.enumParameters(v);

	public function hasEnum(name:String):Bool
		return ownEnums.exists(name);

	public function ctorIndexOf(name:String, ctor:String):Int
		return Type.getEnumConstructs(ownEnums.get(name)).indexOf(ctor);

	public function ctorNameOf(name:String, index:Int):String
		return Type.getEnumConstructs(ownEnums.get(name))[index];

	public function newEnum(name:String, index:Int, ctor:String, params:Array<Dynamic>):Dynamic
		return Type.createEnumIndex(ownEnums.get(name), index, params);

	public function isClassToken(v:Dynamic):Bool
		return Std.isOfType(v, Class);

	public function isEnumToken(v:Dynamic):Bool
		return Std.isOfType(v, Enum);

	public function tokenName(v:Dynamic):String
		return isEnumToken(v) ? Type.getEnumName(v) : Type.getClassName(v);

	public function classToken(name:String):Dynamic
		return own.get(name);

	public function enumToken(name:String):Dynamic
		return ownEnums.get(name);

	public function memberRead(v:Dynamic, name:String):Dynamic
		return Reflect.getProperty(v, name);

	public function memberWrite(v:Dynamic, name:String, value:Dynamic):Void
		Reflect.setProperty(v, name, value);

	public function hasInstanceField(v:Dynamic, name:String):Bool
		return Reflect.field(v, name) != null || Reflect.hasField(v, name);

	public function accessor(v:Dynamic, name:String):Null<Array<Dynamic>->Dynamic> {
		var f = Reflect.field(v, name);
		return Reflect.isFunction(f) ? function(args) return Reflect.callMethod(v, f, args) : null;
	}

	public function staticRead(name:String, field:String, prop:Bool):Dynamic
		return prop ? Reflect.getProperty(own.get(name), field) : Reflect.field(own.get(name), field);

	public function staticWrite(name:String, field:String, value:Dynamic, prop:Bool):Void
		prop ? Reflect.setProperty(own.get(name), field, value) : Reflect.setField(own.get(name), field, value);

	public function superClassName(name:String):Null<String> {
		var c = Type.getSuperClass(own.get(name));
		return c == null ? null : Type.getClassName(c);
	}

	public function classInstanceFields(name:String):Array<String>
		return Type.getInstanceFields(own.get(name));

	public function classStaticFields(name:String):Array<String>
		return Type.getClassFields(own.get(name));

	public function enumCtorNames(name:String):Array<String>
		return Type.getEnumConstructs(ownEnums.get(name));

	public function ctorArityOf(name:String, index:Int):Int {
		var params:Array<String> = ownEnums.get(name).__constructs__[index].__params__;
		return params == null ? 0 : params.length;
	}

	public function enumHostToken(v:Dynamic):Null<Enum<Dynamic>>
		return Type.getEnum(v);

	public function newHostEnum(he:Enum<Dynamic>, name:String, index:Int, ctor:String, params:Array<Dynamic>):Dynamic
		return Type.createEnumIndex(he, index, params);

	public function isPrimToken(v:Dynamic):Bool
		return false;

	public function primTokenName(v:Dynamic):String
		return null;

	public function isOfTypeNamed(v:Dynamic, name:String):Bool
		return Std.isOfType(v, own.exists(name) ? own.get(name) : hostClass(name));

	public function instanceIsOfClass(v:Dynamic, className:String):Bool
		return Std.isOfType(v, own.get(className));

	public function hostIsOfType(v:Dynamic, token:Dynamic):Bool
		return Std.isOfType(v, token);
}
