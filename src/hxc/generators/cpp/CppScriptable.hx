package hxc.generators.cpp;

import hxc.core.Type;
import hxc.core.TypeFunctions;
import hxc.generators.cpp.CppType;

// The cppia host-side scriptable helpers. A `-D scriptable` build emits, per
// class, a `<class>__scriptable` dispatch subclass plus CPPIA_CALL trampolines so a compiled host can run
// cppia scripts that override its methods. These pure helpers classify a haxe type into the CppiaCtx
// push/get/run/return method suffix, the one-letter signature, and the stack-slot size type.
class CppScriptable {
	// The CppiaCtx accessor suffix for a value of this type (an optional argument is boxed, so only String
	// stays typed, everything else becomes Object). It goes by the type's name, where Single, cpp.Float64
	// and a cpp.Reference read differently from the C++ type they are written as.
	public static function scriptType(t:T, optional:Bool):String {
		var s = CppiaGen.typeString(t);
		if (optional) return s == "::String" ? "String" : "Object";
		return switch (s) {
			case "bool": "Int";
			case "int" | "::cpp::Int32": "Int";
			case "Float": "Float";
			case "::String": "String";
			case "Null": "Void";
			case "Void": "Void";
			case "float" | "::cpp::Float32" | "::cpp::Float64": "Float";
			case "::cpp::Int64" | "::cpp::UInt64": "Object";
			case _: "Object";
		};
	}

	// The one-letter signature code for a type.
	public static function scriptSignature(t:T, optional:Bool):String {
		return switch (scriptType(t, optional)) {
			case "Bool": "b";
			case "Int": "i";
			case "Float": "f";
			case "String": "s";
			case "Void" | "void": "v";
			case _: "o";
		};
	}

	// The C++ stack-slot type used to advance the CppiaCtx arg pointer.
	public static function scriptSizeType(t:T, optional:Bool):String {
		return switch (scriptType(t, optional)) {
			case "Object": "void *";
			case "Int": "int";
			case "Bool": "bool";
			case x: x;
		};
	}

	// Whether the script glue for a method of this signature compiles. Haxe 4.3.7 writes it whether it does
	// or not. A static's wrapper converts each argument from a Dynamic and the result to one; a member also
	// has an override that calls the script, which converts them the other way.
	public static function glueCompiles(clazz:TClass, field:TClassField, isStatic:Bool):Bool {
		return switch (TypeFunctions.follow(field.type)) {
			case TFun(sig):
				var ret = CppTypeOf.cppTypeOf(sig.ret);
				!Lambda.exists(sig.args, function(a) return !fromDynamic(CppTypeOf.cppTypeOf(a.t)))
					&& (isStatic ? toDynamic(ret) : fromDynamic(ret) && (TypeFunctions.hasClassFlag(clazz, CInterface) || fromNull(ret)));
			case _: true;
		};
	}

	// Whether the class lists the method for scripts, with a wrapper and an override.
	public static function hasGlue(clazz:TClass, field:TClassField):Bool {
		return glueCompiles(clazz, field, false) && hasSlot(clazz, field);
	}

	// Whether the method has a slot in a script's vtable. cppia numbers the slots by the methods that the
	// tables of a class and its supers list, each where it is first declared.
	public static function hasSlot(clazz:TClass, field:TClassField):Bool {
		var sup = clazz.superClass;
		while (sup != null) {
			var f = sup.c.fields.get(field.name);
			if (f != null) field = f;
			sup = sup.c.superClass;
		}
		return glueCompiles(clazz, field, false);
	}

	static function fromDynamic(t:CppType):Bool {
		return switch (t) {
			// A Dynamic converts to its ::hx::Object *, and so to void *.
			case TCppRawPointer(_, to) | TCppStar(to, _): typeText(to) == "void" || typeText(to) == "hx::Object";
			// MSVC takes the Dynamic or the String itself for a reference to one.
			case TCppReference(to): typeText(to) == "Dynamic" || typeText(to) == "String";
			case _: !isNativeValue(t);
		};
	}

	static function toDynamic(t:CppType):Bool {
		return switch (t) {
			case TCppReference(to): !isNativeValue(to);
			case _: !isNativeValue(t);
		};
	}

	static function fromNull(t:CppType):Bool {
		return switch (t) {
			case TCppReference(_): false;
			case TCppInst(_, _): !isStdString(t);
			case _: true;
		};
	}

	// A C++ struct held by value. An extern without @:structAccess can stand for anything, a void * or a
	// Haxe object too, so its glue is left as Haxe writes it.
	static function isNativeValue(t:CppType):Bool {
		return switch (t) {
			case TCppAutoCast: true;
			case TCppInst(c, _) if (CppTypeOf.isExternClass(c)): TypeFunctions.hasMeta(":structAccess", c.meta) && !isStdString(t);
			case TCppInst(c, _): CppTypeOf.isNativeGenClass(c);
			case _: false;
		};
	}

	// cpp.StdString and cpp.StdStringRef are structs, but do convert to and from a Dynamic.
	static function isStdString(t:CppType):Bool {
		return StringTools.startsWith(typeText(t), "hx::StdString");
	}

	// Without the leading "::", which a @:native name loses when it is written.
	static function typeText(t:CppType):String {
		var text = StringTools.trim(CppTypeText.tcppToString(t));
		return StringTools.startsWith(text, "::") ? text.substr(2) : text;
	}

	// A whole-generation map from an interface
	// method name to a slot id (counting up from 2). Shared across all classes; the boot table lists the
	// names sorted by id, and ScriptableRegisterNameSlots is passed the final count.
	public static var interfaceSlots:Map<String, Int> = new Map();
	public static var interfaceSlotCount:Int = 2;

	public static function resetInterfaceSlots():Void {
		interfaceSlots = new Map();
		interfaceSlotCount = 2;
	}

	// The slot for an interface method name, assigning the next id
	// on first sight.
	public static function cppGetInterfaceSlot(name:String):Int {
		if (interfaceSlots.exists(name)) return interfaceSlots.get(name);
		var result = interfaceSlotCount;
		interfaceSlots.set(name, result);
		interfaceSlotCount++;
		return result;
	}

	// Fold the class's own Method (non-dynamic, TFun) fields onto the base list; an override REPLACES
	// the base entry in place (keeping its slot), others prepend. The referenced-type walk
	// (CppReferenced) keeps only the set; the scriptable vtable needs this exact ordering because
	// cppia looks functions up by index.
	static function currentVirtualFunctionsRev(clazz:TClass, baseFunctions:Array<TClassField>):Array<TClassField> {
		var result = baseFunctions;
		for (elem in clazz.orderedFields) {
			switch [TypeFunctions.followWithAbstracts(elem.type), elem.kind] {
				case [_, Method(MethDynamic)]:
				case [TFun(_), Method(_)]:
					if (TypeFunctions.hasClassFieldFlag(elem, CfOverride) && Lambda.exists(result, function(e) return e.name == elem.name))
						result = [for (e in result) e.name == elem.name ? elem : e];
					else
						result = [elem].concat(result);
				case _:
			}
		}
		return result;
	}

	// currentVirtualFunctionsRev over the super chain (super first),
	// then reversed so the most-derived declaration order reads top-down.
	public static function allVirtualFunctions(clazz:TClass):Array<TClassField> {
		function rec(c:TClass):Array<TClassField>
			return currentVirtualFunctionsRev(c, c.superClass != null ? rec(c.superClass.c) : []);
		var r = rec(clazz);
		r.reverse();
		return r;
	}

	// This class's own virtual functions in declaration order (the __scriptableFunctions table indexes
	// these).
	public static function ownVirtualFunctions(clazz:TClass):Array<TClassField> {
		var r = currentVirtualFunctionsRev(clazz, []);
		r.reverse();
		return r;
	}
}
