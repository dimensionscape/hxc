package hxia.lower;

import hxia.cppia.Kind;
import hxia.cppia.OpTree;
import hxia.lower.JsDirect.DirectHost;

// The page as JsDirect's code sees it, and the module as the embedding API sees it. A script class is
// a class of the page here, so most answers are Haxe's own Type and Reflect.
@:access(js.Boot)
class DirectWorld implements DirectHost implements hxia.ScriptWorld {
	static final signatures = new HostSignatures();
	static var classes(get, never):haxe.DynamicAccess<Dynamic>;
	static var enums(get, never):haxe.DynamicAccess<Dynamic>;

	static inline function get_classes():haxe.DynamicAccess<Dynamic>
		return js.Syntax.code("$hxClasses");

	static inline function get_enums():haxe.DynamicAccess<Dynamic>
		return js.Syntax.code("$hxEnums");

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
		return signatures.field(standIn(type), name);

	public function result(type:String, name:String):Kind
		return signatures.result(standIn(type), name);

	// The class whose members a stand-in has in place of the page's own
	static function standIn(type:String):String
		return switch (type) {
			case "StringBuf": "hxia.lower.CppStringBuf";
			case "haxe.io.BytesBuffer": "hxia.lower.CppBytesBuffer";
			case _: type;
		};

	public function hostClass(name:String):Dynamic {
		return switch (name) {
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
			case _:
				var c = classes.get(name);
				c == null && StringTools.endsWith(name, "_Impl_") ? abstractClass(name) : c;
		};
	}

	// The statics of an abstract are in an object Haxe registers nowhere. It is a variable of the
	// page's program, which eval, called by its own name, still sees.
	static function abstractClass(name:String):Dynamic {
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

	public function read(v:Dynamic, name:String):Dynamic
		return Reflect.field(v, name);

	public function isOf(v:Dynamic, t:Dynamic):Bool
		return Std.isOfType(v, t);

	public function checkCast(v:Dynamic, t:Dynamic):Dynamic {
		if (Std.isOfType(v, t))
			return v;
		return badCast();
	}

	// hxcpp's words. Its cppia refuses null too, where a compiled cast gives null back
	public function badCast():Dynamic
		throw "Invalid Cast";

	// An object read as an Int: an Int64 gives its low half, anything else 0
	public function lowInt(v:Dynamic):Int
		return haxe.Int64.isInt64(v) ? (v : haxe.Int64).low : 0;

	public function int64(v:Dynamic):Dynamic
		return Std.isOfType(v, Float) ? haxe.Int64.ofInt(v) : v;

	// The value a catch sees: what was thrown, out of the exception js carried it in
	public function raw(e:Dynamic):Dynamic {
		if (Std.isOfType(e, haxe.ValueException))
			return (e : haxe.ValueException).value;
		if (js.Syntax.instanceof(e, js.lib.Error.TypeError) && !Std.isOfType(e, haxe.Exception)) {
			// hxcpp's words for a member of null
			var text:String = e.message;
			if (text.indexOf("of null") >= 0 || text.indexOf("of undefined") >= 0 || text.indexOf("not a function") >= 0) {
				onNull(e);
				return "Null Object Reference";
			}
		}
		return e;
	}

	// The js error behind a "Null Object Reference", for a host that wants to log it
	public static dynamic function onNull(e:js.lib.Error):Void {}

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
