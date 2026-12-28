package hxia.lower;

import hxia.interp.HostRegistry;
import hxia.interp.Mediator;

// The `$host` seam the lowered T1 code calls into, backed by the same HostRegistry (and therefore
// the same NeutralStd bindings) the T3 interpreter uses. Sharing the registry means a T1/T3
// difference is always a lowering difference, never two different std surfaces. The dispatch order
// follows Interp.callStatic/construct/callMember.
class JsHost implements hxia.ScriptWorld {
	final registry:HostRegistry;
	final mediator:Mediator;

	public function new(registry:HostRegistry, ?mediator:Mediator) {
		this.registry = registry;
		this.mediator = mediator != null ? mediator : new Mediator(null, function(t, m) return registry.memberBinding(t, m));
	}

	// The lowered module's script tables (classes, statics, static vars, enum descriptors) and its
	// $enum builder, handed over at load so reflection over a script type is answered by the script
	// world and the host can construct script enum values (Type.createEnum).
	var SC:Dynamic = null;
	var SS:Dynamic = null;
	var SV:Dynamic = null;
	var ED:Dynamic = null;
	var mkEnum:Dynamic = null;

	public function bindTables(sc:Dynamic, ss:Dynamic, sv:Dynamic, ?ed:Dynamic, ?mk:Dynamic):Void {
		this.SC = sc;
		this.SS = ss;
		this.SV = sv;
		this.ED = ed;
		this.mkEnum = mk;
	}

	// A host enum's constructor named by the script. On js a host enum value is itself on both sides, so
	// it also crosses inside an array, an object or a closure's result; $ix and $pr read either kind.
	public function hostEnum(type:String, ctor:String, args:Array<Dynamic>, isRef:Bool):Dynamic {
		var dotted = hxia.HostCore.typeName(type);
		var he = Type.resolveEnum(dotted);
		if (he == null)
			throw "hxia: cannot resolve host enum '" + dotted + "'";
		if (Type.getEnumConstructs(he).indexOf(ctor) < 0)
			throw "No such constructor " + ctor;
		if (isRef && !hxia.HostCore.isConstant(he, ctor))
			return Reflect.makeVarArgs(function(a:Array<Dynamic>) return Type.createEnum(he, ctor, a));
		return Type.createEnum(he, ctor, args);
	}

	public function enumIndexOf(v:Dynamic):Int
		return Type.enumIndex(v);

	public function enumParam(v:Dynamic, i:Int):Dynamic
		return Type.enumParameters(v)[i];

	// What the lowered code prints any value with
	public function text(v:Dynamic):String
		return hxia.interp.Values.text(v);

	public function badCast(to:String):Dynamic
		throw "Cannot cast to " + to;

	public function lowInt(v:Dynamic):Int
		return JsValues.lowInt(v);

	public function raw(e:Dynamic):Dynamic
		return JsValues.raw(e);

	public function wrapValue(v:Dynamic):Dynamic
		return new haxe.ValueException(v);

	public function refuseSuper(cls:String, hostClass:String):Dynamic
		return hxia.HostCore.refuseSuper(cls, hostClass);

	// The exception behind an instance of a script class that extends haxe.Exception
	public function newError(args:Array<Dynamic>):haxe.Exception
		return hxia.HostCore.newError(args[0], isScriptValue(args[1]) ? args[1].__err : args[1]);

	// The checked cast to a class, an interface or an enum
	public function castTo(v:Dynamic, type:String):Dynamic {
		var c = Reflect.field(SC, type);
		if (v == null || !hxia.HostCore.testsCast(registry, type, c != null, c != null && c.__iface == true, isScriptValue(v)) || isOfAny(v, type))
			return v;
		return badCast(hxia.HostCore.typeName(type));
	}

	// `is` by name, for a type of the module or of the host
	public function isOfAny(v:Dynamic, type:String):Bool
		return isScriptValue(v) ? type == "Dynamic" || instanceIsOfClass(v, type)
			: Reflect.field(ED, type) != null ? isWrapper(v) && v.__e == type : isOfType(v, type);

	// Whether an application's policy has to be asked before a host value's field is touched
	public function isGuarded():Bool
		return mediator.guarded;

	public function getField(o:Dynamic, name:String):Dynamic
		return mediator.getField(o, name);

	public function setField(o:Dynamic, name:String, v:Dynamic):Dynamic {
		mediator.setField(o, name, v);
		return v;
	}

	static inline function isWrapper(v:Dynamic):Bool
		return v != null && Reflect.field(v, "__e") != null && Reflect.field(v, "__i") != null;

	// The script's value world has null, not undefined. A js host hands back undefined for an absent
	// value (haxe.ds.StringMap.get on a missing key), and while it compares equal to null it does not
	// print as one: the script would see "undefined" where T3 and every other host say "null".
	// Normalize at the seam, which is the only place it can leak in.
	static inline function wrapRet(v:Dynamic):Dynamic
		return v == null ? null : v;

	// A host static: a registry binding first, else a reflective call on an authority-free std class
	// through the mediated seam (the same two-step the interpreter uses).
	public function callStatic(type:String, member:String, args:Array<Dynamic>):Dynamic {
		// Type.*/Reflect.* over a SCRIPT value cannot go to the host: a script instance is a plain JS
		// object of a generated constructor, so the host reflection sees nothing. Both are the shared
		// WorldReflect policy, answered through this class's ScriptWorld implementation.
		if (type == "Reflect" || type == "Type") {
			var handled = type == "Reflect"
				? hxia.WorldReflect.reflect(this, member, args)
				: hxia.WorldReflect.type(this, member, args);
			if (handled != hxia.WorldReflect.NotHandled)
				return handled;
		}
		// Std.isOfType with a RUNTIME token (the isTrue-loop shape): the token may be a script class
		// constructor, an interface, a script-enum descriptor, or a primitive name string ($classof falls
		// back to the type name when the host has no runtime Class, e.g. Int/Float on js).
		if (type == "Std") {
			switch (member) {
				case "isOfType":
					return stdIs(args[0], args[1]);
				case "downcast", "instance":
					return stdIs(args[0], args[1]) ? args[0] : null;
				case _:
			}
		}
		// The host would wrap an instance of a script's own exception class as a mere value
		if (type == "haxe.Exception" && (member == "caught" || member == "thrown") && isScriptValue(args[0])
			&& instanceIsOfClass(args[0], "haxe.Exception"))
			return args[0];
		return wrapRet(hxia.HostCore.callStaticTail(registry, mediator, type, member, args));
	}

	public function construct(type:String, args:Array<Dynamic>):Dynamic {
		return hxia.HostCore.construct(registry, type, args);
	}

	public function callMember(o:Dynamic, member:String, args:Array<Dynamic>):Dynamic {
		// The cppia map remap (setString/getInt/...) applies only to map receivers; translating it
		// unconditionally would clobber same-named methods elsewhere (e.g. Bytes.getString).
		if (Std.isOfType(o, haxe.Constraints.IMap))
			member = hxia.HostCore.mapMethodShim(member);
		return wrapRet(mediator.callMethod(o, member, args));
	}


	public function getStatic(type:String, member:String):Dynamic {
		// Math's constants before the neutral reflective read: native js Math has no "NaN"/"PI" property,
		// so Reflect.field would return undefined and NaN comparisons silently change (undefined ==
		// undefined is true where NaN == NaN must be false).
		if (type == "Math") {
			switch (member) {
				case "NaN": return Math.NaN;
				case "POSITIVE_INFINITY": return Math.POSITIVE_INFINITY;
				case "NEGATIVE_INFINITY": return Math.NEGATIVE_INFINITY;
				case "PI": return Math.PI;
				case _:
			}
		}
		var neutral = registry.neutralStaticClass(type);
		if (neutral != null)
			return wrapRet(mediator.getField(neutral, member));
		var cls = Type.resolveClass(type);
		return cls != null ? wrapRet(mediator.getField(cls, member)) : null;
	}

	// Std.isOfType against a runtime token of any world - the shared dispatch over T1 tokens.
	function stdIs(v:Dynamic, token:Dynamic):Bool
		return hxia.WorldReflect.isOfType(this, v, token);

	public function isOfTypeNamed(v:Dynamic, name:String):Bool
		return isOfType(v, name);

	public function instanceIsOfClass(v:Dynamic, className:String):Bool {
		var c = Reflect.field(SC, className);
		if (c != null && js.Syntax.instanceof(v, c))
			return true;
		// An interface: instances never chain to its constructor, so consult the __ifs flags.
		var ifs:Dynamic = Reflect.field(v, "__ifs");
		return ifs != null && Reflect.field(ifs, className) == true;
	}

	public function hostIsOfType(v:Dynamic, token:Dynamic):Bool
		return Std.isOfType(v, token);

	// A static write to a neutral-static host type reaches the real class (haxe.Serializer.USE_CACHE
	// must be visible to the shim's constructor), the interpreter's setStatic host fallback.
	public function setStatic(type:String, member:String, v:Dynamic):Dynamic {
		var neutral = registry.neutralStaticClass(type);
		if (neutral != null) {
			mediator.setField(neutral, member, v);
			return v;
		}
		var cls = Type.resolveClass(type);
		if (cls != null)
			mediator.setField(cls, member, v);
		return v;
	}

	// `is` against a host type, by name (the lowered code handles script classes itself).
	public function isOfType(v:Dynamic, t:String):Bool {
		var shim = hxia.HostCore.shimTypeNames(v);
		if (shim != null)
			return shim.indexOf(t) >= 0;
		return switch (t) {
			case "Dynamic": true;
			case "Int" | "UInt": Std.isOfType(v, Int);
			case "Float" | "Single": Std.isOfType(v, Float);
			case "Bool": Std.isOfType(v, Bool);
			// A class/enum descriptor used as a value is an instance of Class / Enum (and nothing
			// else) - the interpreter's PrimType.matches rule.
			case "Class": isScriptClass(v);
			case "Enum": isEnumDesc(v);
			case _:
				var cls = Type.resolveClass(t);
				var he = cls == null ? Type.resolveEnum(t) : null;
				he != null ? Reflect.isEnumValue(v) && Type.getEnum(v) == he : cls != null && Std.isOfType(v, cls);
		};
	}

	// $bset masks a store into a Bytes backing array; the receiver test lives here because the
	// lowered JS cannot see the Haxe NeutralBytes class.
	public function global(name:String, args:Array<Dynamic>):Dynamic
		return hxia.Globals.call(name, args);

	public function isBytes(o:Dynamic):Bool
		return Std.isOfType(o, hxia.interp.NeutralBytes);

	// A type with no runtime Class on this host (Int/Float/Class/Enum on js) resolves to an interned
	// name TOKEN, not the raw string - a raw string would be indistinguishable from a string value
	// (Type.typeof(Class) must be TObject, never TClass(String)). The interpreter's PrimType.of.
	final primTokens:Map<String, Dynamic> = new Map();

	public function classOf(t:String):Dynamic {
		var cls = Type.resolveClass(t);
		if (cls != null)
			return cls;
		var tok = primTokens.get(t);
		if (tok == null) {
			tok = {__ptype: t, toString: function() return t};
			primTokens.set(t, tok);
		}
		return tok;
	}

	// ---- hxia.ScriptWorld: the tier-neutral script-value surface, answered with the lowered
	// module's tables and wrapper shapes. The script-aware serializer programs against this, so the
	// exact same serializer code runs on T1 and T3.
	public function isInstance(v:Dynamic):Bool
		return isScriptValue(v);

	public function instanceClassName(v:Dynamic):String
		return Reflect.field(v, "__cname");

	public function instanceFieldNames(v:Dynamic):Array<String>
		return Reflect.fields(v).filter(function(f) return f != "__sc" && f != "__cname" && f != "__b" && f != "__err");

	public function getInstanceField(v:Dynamic, name:String):Dynamic
		return Reflect.field(v, name);

	public function setInstanceField(v:Dynamic, name:String, value:Dynamic):Void
		Reflect.setField(v, name, value);

	public function hasClass(name:String):Bool
		return SC != null && Reflect.field(SC, name) != null;

	public function createEmpty(name:String):Dynamic
		return js.Syntax.construct(Reflect.field(SC, name));

	public function isEnumVal(v:Dynamic):Bool
		return isWrapper(v);

	public function enumTypeName(v:Dynamic):String
		return Reflect.field(v, "__e");

	public function enumIndex(v:Dynamic):Int
		return Reflect.field(v, "__i");

	public function enumCtor(v:Dynamic):String
		return Reflect.field(v, "__n");

	public function enumParams(v:Dynamic):Array<Dynamic>
		return Reflect.field(v, "__p");

	public function hasEnum(name:String):Bool
		return ED != null && Reflect.field(ED, name) != null;

	public function ctorIndexOf(name:String, ctor:String):Int
		return (Reflect.field(Reflect.field(ED, name), "ctors") : Array<Dynamic>).indexOf(ctor);

	public function ctorNameOf(name:String, index:Int):String
		return (Reflect.field(Reflect.field(ED, name), "ctors") : Array<Dynamic>)[index];

	public function newEnum(name:String, index:Int, ctor:String, params:Array<Dynamic>):Dynamic
		return mkEnum(name, index, ctor, params);

	public function isClassToken(v:Dynamic):Bool
		return isScriptClass(v);

	public function isEnumToken(v:Dynamic):Bool
		return isEnumDesc(v);

	public function tokenName(v:Dynamic):String {
		var cn = Reflect.field(v, "__cname");
		return cn != null ? cn : Reflect.field(v, "__ename");
	}

	public function classToken(name:String):Dynamic
		return Reflect.field(SC, name);

	public function enumToken(name:String):Dynamic
		return Reflect.field(ED, name);

	// Plain JS property semantics: a member read finds prototype methods too (unbound), the
	// same access the pre-ScriptWorld Reflect cases used.
	public function memberRead(v:Dynamic, name:String):Dynamic
		return Reflect.field(v, name);

	public function memberWrite(v:Dynamic, name:String, value:Dynamic):Void
		Reflect.setField(v, name, value);

	public function hasInstanceField(v:Dynamic, name:String):Bool
		return Reflect.hasField(v, name) || Reflect.field(v, name) != null;

	public function accessor(v:Dynamic, name:String):Null<Array<Dynamic>->Dynamic> {
		var f = Reflect.field(v, name);
		if (!Reflect.isFunction(f))
			return null;
		return function(args) return Reflect.callMethod(v, f, args);
	}

	public function staticRead(name:String, field:String, prop:Bool):Dynamic {
		if (prop) {
			var g = Reflect.field(SS, name + ".get_" + field);
			if (g != null)
				return Reflect.callMethod(null, g, []);
		}
		return staticReadRaw(name, field);
	}

	public function staticWrite(name:String, field:String, value:Dynamic, prop:Bool):Void {
		if (prop) {
			var st = Reflect.field(SS, name + ".set_" + field);
			if (st != null) {
				Reflect.callMethod(null, st, [value]);
				return;
			}
		}
		Reflect.setField(SV, name + "." + field, value);
	}

	public function superClassName(name:String):Null<String> {
		var proto = Reflect.field(Reflect.field(SC, name), "prototype");
		var sp = js.Syntax.code("Object.getPrototypeOf({0})", proto);
		return (sp != null && Reflect.field(sp, "__cname") != null) ? Reflect.field(sp, "__cname") : null;
	}

	public function classInstanceFields(name:String):Array<String> {
		var cls = Reflect.field(SC, name);
		var lst:Array<String> = Reflect.field(cls, "__ifields");
		return lst != null ? lst.copy() : protoFields(cls);
	}

	public function classStaticFields(name:String):Array<String>
		return classFields(name);

	public function createInstance(name:String, args:Array<Dynamic>):Dynamic
		return instantiate(Reflect.field(SC, name), args);

	public function createDefaulted(name:String):Dynamic
		return instantiate(Reflect.field(SC, name), null);

	public function enumCtorNames(name:String):Array<String>
		return (Reflect.field(Reflect.field(ED, name), "ctors") : Array<String>).copy();

	public function ctorArityOf(name:String, index:Int):Int
		return (Reflect.field(Reflect.field(ED, name), "arity") : Array<Int>)[index];

	public function enumHostToken(v:Dynamic):Null<Enum<Dynamic>>
		return Reflect.field(v, "__he");

	public function newHostEnum(he:Enum<Dynamic>, name:String, index:Int, ctor:String, params:Array<Dynamic>):Dynamic
		return Type.createEnum(he, ctor, params);

	public function isPrimToken(v:Dynamic):Bool
		return v != null && Reflect.field(v, "__ptype") != null;

	public function primTokenName(v:Dynamic):String
		return Reflect.field(v, "__ptype");

	// A script class is a generated JS constructor tagged __cname; its instances carry __sc. Anything
	// not involving one of those is left to the host (NotHandled).
	static var NotHandled:Dynamic = {hxiaNotHandled: true};

	// __sc lives on the prototype, so this must be a plain property read - Reflect.hasField only sees
	// own fields and would report false for every script instance.
	static inline function isScriptValue(v:Dynamic):Bool
		return v != null && Reflect.field(v, "__sc") == true;

	static inline function isScriptClass(c:Dynamic):Bool
		return c != null && Reflect.field(c, "__cname") != null && Reflect.isFunction(c);

	static inline function isEnumDesc(v:Dynamic):Bool
		return v != null && Reflect.field(v, "__ename") != null;

	// A static read: the var table first, then a static method as a value.
	function staticReadRaw(cn:String, name:String):Dynamic {
		var key = cn + "." + name;
		if (Reflect.hasField(SV, key))
			return Reflect.field(SV, key);
		return Reflect.field(SS, key);
	}

	// A lowered class's js constructor only fills the fields with their types' zeros, as cpp does
	function instantiate(cls:Dynamic, args:Null<Array<Dynamic>>):Dynamic {
		var o = js.Syntax.construct(cls);
		var ctor = Reflect.field(o, "__ctor");
		if (ctor != null && args != null)
			Reflect.callMethod(o, ctor, args);
		return o;
	}

	// Static fields of a script class: the SS/SV keys with this class's prefix (method and var
	// statics respectively), matching the interpreter's ScriptClass.staticFields.
	function classFields(cn:String):Array<String> {
		var out:Array<String> = [];
		var prefix = cn + ".";
		for (k in Reflect.fields(SS))
			if (StringTools.startsWith(k, prefix) && k.indexOf(".", prefix.length) < 0)
				out.push(k.substr(prefix.length));
		for (k in Reflect.fields(SV))
			if (StringTools.startsWith(k, prefix) && k.indexOf(".", prefix.length) < 0) {
				var n = k.substr(prefix.length);
				if (n != "__meta__" && out.indexOf(n) < 0)
					out.push(n);
			}
		return out;
	}

	// Instance fields of a script class: every enumerable name up the prototype chain, minus the
	// interpreter-facing tags, matching what Type.getInstanceFields reports for a script class.
	static function protoFields(cls:Dynamic):Array<String> {
		var out:Array<String> = [];
		var p:Dynamic = Reflect.field(cls, "prototype");
		while (p != null) {
			for (f in Reflect.fields(p))
				if (f != "__sc" && f != "__cname" && f != "constructor" && f != "__ctor" && out.indexOf(f) < 0)
					out.push(f);
			p = js.Syntax.code("Object.getPrototypeOf({0})", p);
		}
		return out;
	}
}
