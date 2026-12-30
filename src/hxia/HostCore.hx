package hxia;

import hxia.interp.HostRegistry;
import hxia.interp.Mediator;

// Tier-neutral host dispatch policy shared by the T3 interpreter and the T1 js host: the
// pieces of the universal host API that never touch script-value representation (policy
// that does goes through ScriptWorld instead). A rule here lands on every tier at once,
// which is the point - these all started as duplicated code that had to be fixed twice.
class HostCore {
	// HXCPP-ARTIFACT IMPERSONATION. A standard cppia artifact calls hxcpp's typed map methods
	// (setInt/getString/...), which exist on no other host, so every tier translates them back to
	// the IMap API. A NEUTRAL artifact (hxc -D hxia) never emits them, and a host that only ever
	// loads neutral artifacts can turn the impersonation off - which also proves an artifact's
	// neutrality instead of asserting it.
	public static var impersonateArtifacts:Bool = true;

	// The cppia carries typed map methods (setInt/getString/...); they resolve to set/get
	// on the IMap interface. Apply only to map RECEIVERS - translating unconditionally
	// clobbers same-named methods elsewhere (e.g. Bytes.getString).
	public static function mapMethodShim(m:String):String {
		if (!impersonateArtifacts)
			return m;
		return switch (m) {
			case "setInt" | "setString" | "setFloat" | "setBool" | "setInt64" | "setObject": "set";
			case "getInt" | "getString" | "getFloat" | "getBool" | "getInt64" | "getObject": "get";
			case _: m;
		};
	}

	// The cppia flattens generic type params into the type name (`new Array<Object>()` ->
	// "Array.Object"), but constructors are registered under the base name. If the full
	// name is not bound, strip trailing param segments until a registered ctor is found.
	public static function construct(registry:HostRegistry, type:String, args:Array<Dynamic>):Dynamic {
		if (!registry.hasNew(type)) {
			var t = type;
			while (t.indexOf(".") >= 0) {
				t = t.substr(0, t.lastIndexOf("."));
				if (registry.hasNew(t))
					return registry.construct(t, args);
			}
		}
		return registry.construct(type, args);
	}

	#if js
	static var marked = false;

	// Notes on each function of the page that takes any number of arguments how many it takes before those. A script
	// gives them as one list, as C++ does, and the page one by one
	public static function markRest(classOf:String->Dynamic):Void {
		if (marked)
			return;
		marked = true;
		HostSignatures.eachRest((type, mark, name, before) -> {
			var c:Dynamic = classOf(type);
			var on:Dynamic = c == null || mark == "!" ? c : c.prototype;
			var f:Dynamic = on == null || name == "new" ? c : js.Syntax.field(on, name);
			if (js.Syntax.typeof(f) == "function")
				isRest(f, before);
		});
	}

	public static function isRest(f:Dynamic, before:Int):Void {
		js.Syntax.code("Object.defineProperty({0}, '__rest__', {value: {1}, configurable: true})", f, before);
	}

	// The arguments of a script's call as js gives them to the function
	public static function spread(f:Dynamic, args:Array<Dynamic>):Array<Dynamic> {
		if (f == null)
			return args;
		// A method bound to its object
		var before:Null<Int> = f.__rest__ != null ? f.__rest__ : f.method != null ? f.method.__rest__ : null;
		return before != null && args.length == before + 1 && js.Syntax.code("Array.isArray({0})", args[before]) ? args.slice(0, before).concat(args[before]) : args;
	}

	// Such a function as a value for a script, which calls it with a list. The page may be given it too
	public static function listed(f:Dynamic):Dynamic {
		if (f == null || f.__rest__ == null)
			return f;
		if (f.__listed__ == null) {
			var made:Dynamic = js.Syntax.code("function(...given) { return {0}.apply(this, {1}({0}, given)); }", f, spread);
			made.__of__ = f;
			js.Syntax.code("Object.defineProperty({0}, '__listed__', {value: {1}, configurable: true})", f, made);
		}
		return f.__listed__;
	}
	#end

	// Whether an enum's constructor takes nothing, and so is a value rather than a function
	public static function isConstant(e:Enum<Dynamic>, ctor:String):Bool {
		for (v in Type.allEnums(e))
			if (Type.enumConstructor(v) == ctor)
				return true;
		return false;
	}

	// The name a script's author would give a type of the module's table: "int" is Int, "::a::B" is a.B,
	// and an array's items are not part of its name
	public static function typeName(raw:String):String {
		var t = StringTools.replace(StringTools.startsWith(raw, "::") ? raw.substr(2) : raw, "::", ".");
		return switch (t) {
			case "int" | "unsigned int" | "short" | "unsigned char": "Int";
			case "float" | "double": "Float";
			case "bool": "Bool";
			case _: StringTools.startsWith(t, "Array.") ? "Array" : t;
		};
	}

	// A script class may extend its own module's classes and haxe.Exception. Any other host class would
	// open its insides to the module, past everything the Mediator is there to decide.
	public static function refuseSuper(cls:String, hostClass:String):Dynamic
		throw new hxia.interp.InterpError("hxia: " + cls + " extends the host class " + hostClass
			+ ", which a sandboxed module cannot do");

	// Whether a checked cast to a type has to look at the value. A class of the module or one the
	// application exposed does; an interface of the module or a class of the std lets a host value
	// through, since host isOfType is unreliable across the neutral-static seam.
	public static function testsCast(registry:HostRegistry, type:String, declared:Bool, isInterface:Bool, ofScript:Bool):Bool
		return registry.exposes(type) || (declared && (ofScript || !isInterface));

	// The exception behind an instance of a script class that extends haxe.Exception
	public static function newError(message:Dynamic, before:Dynamic):haxe.Exception
		return new haxe.Exception(hxia.interp.Values.text(message), Std.isOfType(before, haxe.Exception) ? before : null);

	// The neutral std shims stand in for host types that cannot be used directly across the
	// script boundary, so `is` against the real type must hold for them. Returns the type
	// names a value answers to, or null when it is not a shim.
	public static function shimTypeNames(v:Dynamic):Null<Array<String>> {
		if (Std.isOfType(v, hxia.interp.NeutralBytes))
			return ["haxe.io.Bytes", "Bytes"];
		if (Std.isOfType(v, hxia.interp.NeutralStringBuf))
			return ["StringBuf"];
		if (Std.isOfType(v, hxia.interp.NeutralList))
			return ["haxe.ds.List", "List"];
		if (Std.isOfType(v, hxia.interp.NeutralBytesBuffer))
			return ["haxe.io.BytesBuffer"];
		return null;
	}

	// The host-static tail every tier ends dispatch with: a registry binding first, else a
	// reflective call on an authority-free (neutral-static) std class through the mediated
	// seam, else the registry's own miss handling (which raises the unbound-static error).
	public static function callStaticTail(registry:HostRegistry, mediator:Mediator, type:String, member:String,
			args:Array<Dynamic>):Dynamic {
		if (registry.hasStatic(type, member))
			return registry.staticCall(type, member, args);
		var neutral = registry.neutralStaticClass(type);
		if (neutral != null)
			return mediator.callMethod(neutral, member, args);
		return registry.staticCall(type, member, args);
	}
}
