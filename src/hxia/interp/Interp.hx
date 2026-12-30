package hxia.interp;

import haxe.io.Bytes;
import hxia.cppia.ModuleIR;
import hxia.cppia.Decoder;
import hxia.cppia.Kind;
import hxia.cppia.OpTree;
import hxia.cppia.Typer;
import hxia.Runtime.Limits;
import hxia.Errors;

// The sandboxed-tier interpreter: compiles a decoded module's op tree into Frame->Dynamic closures
// and runs it. Script values are host values (shared heap). Static calls resolve to script methods
// first, then to the host registry (the capability boundary). Execution is metered (fuel at loop
// back-edges and calls, call depth, allocation) for DoS resistance; the meter does not bound time
// spent inside a host native (SECURITY.md 4).
class Interp implements hxia.ScriptWorld {
	final strings:Array<String>;
	final types:Array<String>;
	final registry:HostRegistry;
	final tree:ModuleTree;
	// What each op yields, so an Int sum wraps at 32 bits on js too and a null stored as an Int is 0
	final typer:Typer;
	// "Type.method" -> the FUN op node of a script static method.
	final scriptStatics:Map<String, OpNode> = new Map();
	// Cache the closure a script static method yields when read as a value, so two reads return the
	// same closure and Reflect.compareMethods(C.m, C.m) holds.
	final scriptStaticClosures:Map<String, Dynamic> = new Map();
	// "EnumType.Ctor" -> constructor index (position, = index; the writer sorts by it).
	final enumCtorIndex:Map<String, Int> = new Map();
	// Type name -> its script-class descriptor (ctor + instance methods), for `new` and dispatch.
	final scriptClasses:Map<String, ScriptClass> = new Map();
	// Enum type name -> its descriptor, for Type reflection over script enums.
	final scriptEnums:Map<String, ScriptEnum> = new Map();
	// Canonical instances of no-argument script enum constructors, so `A == A` holds like Haxe.
	final enumSingletons:Map<String, EnumValue> = new Map();
	// A host-class CLASSOF token -> the type name it was built from. The interpreter can present
	// distinct Class objects for one class across the neutral-static boundary, so a name-based
	// isOfType fallback needs the reliable compile-time name rather than Type.getClassName.
	final hostTokenNames:haxe.ds.ObjectMap<Dynamic, String> = new haxe.ds.ObjectMap();
	// "Class.field" -> current value of a script static var; its initializers run before main.
	final scriptStaticVars:Map<String, Dynamic> = new Map();
	final pendingStatics:Array<{key:String, type:String, body:Null<OpNode>}> = [];
	final pendingInits:Array<OpNode> = [];
	var mainCall:Null<OpNode>;

	// Metering
	final fuelLimit:Int;
	final maxDepth:Int;
	final maxAlloc:Int;
	var fuel:Int = 0;
	var depth:Int = 0;
	var alloc:Int = 0;

	// The single mediated seam for all reflective host access
	final mediator:Mediator;

	// Hxcpp keeps a per-String "is UTF8-encoded" flag, and StringMap hashes the raw char buffer, so a
	// cppia string constant (materialized by Bytes.getString) and the same text produced by the
	// serializer's urlDecode path can be `==`-equal yet hash differently, making a unicode map key set
	// on one and looked up with the other miss. substr(0) reallocates into hxcpp's canonical encoding,
	// aligning the two; on the other targets it is an identity no-op.
	static inline function normStr(s:String):String {
		#if cpp
		return s.substr(0);
		#else
		return s;
		#end
	}

	public function new(ir:ModuleIR, registry:HostRegistry, ?limits:Limits, ?mediator:Mediator) {
		this.registry = registry;
		this.mediator = mediator != null ? mediator : new Mediator(null, function(t, m) return registry.memberBinding(t, m));
		this.strings = [for (b in ir.strings) normStr(b.getString(0, b.length))];
		this.types = [for (b in ir.types) b.getString(0, b.length)];
		this.tree = Decoder.decode(ir);
		this.typer = new Typer(tree, strings, types, hxia.HostSignatures.sandboxed());
		index();
		installSerialization();
		installResources();
		this.mainCall = tree.hasMain ? tree.main : null;
		this.fuelLimit = limits != null && limits.fuelPerCall != null ? limits.fuelPerCall : 100000000;
		this.maxDepth = limits != null && limits.maxCallDepth != null ? limits.maxCallDepth : 2000;
		this.maxAlloc = limits != null && limits.maxAllocBytes != null ? limits.maxAllocBytes : 1000000000;
	}

	inline function burnFuel():Void {
		if (--fuel < 0)
			throw new BudgetError(Fuel, "?", {file: "?", line: 0});
	}

	inline function countAlloc(n:Int):Void {
		alloc += n;
		if (alloc > maxAlloc)
			throw new BudgetError(AllocBytes, "?", {file: "?", line: 0});
	}

	function index():Void {
		for (d in tree.decls) {
			if (d.kind == "enum") {
				var enumName = types[d.ints[0]];
				var se = new ScriptEnum(enumName);
				for (i in 0...d.enumCtors.length) {
					var ctorName = strings[d.enumCtors[i][0]];
					enumCtorIndex.set(enumName + "." + ctorName, i);
					se.ctorNames.push(ctorName);
					se.ctorArity.push(d.enumCtors[i][1]);
				}
				se.metaExpr = d.enumMeta;
				scriptEnums.set(enumName, se);
				continue;
			}
			var className = types[d.ints[0]];
			var sc = new ScriptClass(className, this);
			sc.isInterface = d.kind == "interface";
			var superId = d.ints[1];
			if (superId >= 0 && superId < types.length && types[superId] != "")
				sc.superName = types[superId];
			// classDecl ints: [instId, superId, nIfaces, ifaceId...]. Record interface names so
			// scriptClassImplements can answer `is`/checked-cast against implemented interfaces.
			var nIfaces = d.ints[2];
			for (k in 0...nIfaces) {
				var ifId = d.ints[3 + k];
				if (ifId >= 0 && ifId < types.length)
					sc.interfaces.push(types[ifId]);
			}
			for (f in d.fields) {
				if (f.kind == "var") {
					// An extern (non-physical) var is a property with no backing storage - it compiles
					// to get_/set_ calls at use sites - so it is not a runtime field and must not appear
					// in Type.getInstanceFields/getClassFields. VAR ints: [static, read, write, extern, ...].
					if (f.ints[3] == 1)
						continue;
					// Static var: remember its initializer to run before main (instance vars are
					// set by the constructor body).
					var isStatic = f.ints[0] == 1;
					var vname = strings[f.ints[4]];
					if (isStatic) {
						pendingStatics.push({key: className + "." + vname, type: typer.typeName(f.ints[5]), body: f.body});
						sc.staticFields.push(vname);
					} else {
						sc.instanceVars.push(vname);
						if (f.ints[5] >= 0 && f.ints[5] < types.length)
							sc.instanceVarTypes.set(vname, types[f.ints[5]]);
					}
					continue;
				}
				if (f.kind != "function" || f.body == null)
					continue;
				var isStatic = f.ints[0] == 1;
				var name = strings[f.ints[2]];
				// The constructor is emitted with the static flag but has a `this` body; key it
				// by name so `new` allocates and runs it with the fresh instance as thisv.
				if (name == "new")
					sc.ctor = f.body;
				else if (name == "__init__")
					// A class static initializer (`__init__`); run before main, not a user field.
					pendingInits.push(f.body);
				else if (isStatic) {
					scriptStatics.set(className + "." + name, f.body);
					sc.staticFields.push(name);
				} else
					sc.methods.set(name, f.body);
			}
			// A class with only static members is still registered so `new`/dispatch can find it.
			scriptClasses.set(className, sc);
		}
		// Resolve super links now that every class is registered.
		for (sc in scriptClasses)
			if (sc.superName != null)
				sc.superClass = scriptClasses.get(sc.superName);
	}

	// Evaluate static-var initializers once, before main. Declaration order across the module;
	// good enough for the corpus (cross-static init dependencies are rare and forward-declared).
	function initStatics():Void {
		// Every var holds its type's zero until its own initializer has run, which one before it may read.
		for (p in pendingStatics)
			scriptStaticVars.set(p.key, emptyFieldDefault(p.type));
		for (p in pendingStatics)
			if (p.body != null)
				scriptStaticVars.set(p.key, compileAs(p.body, Kind.ofType(p.type))(new Frame()));
		// Class static initializers (__init__) run after the static vars exist, since they assign to
		// them (often through a property setter), matching Haxe's class-init order before main.
		for (body in pendingInits)
			compile(body)(new Frame());
	}

	public function run():Void {
		boot();
		if (mainCall == null)
			return;
		compile(mainCall)(new Frame());
	}

	// Static vars + class initializers, without main: the embedding API's explicit boot step
	// (PLATFORM.md's load -> verify -> link -> boot -> serve lifecycle). Idempotent, so a
	// host that boots explicitly and then calls run does not initialize twice.
	public function boot():Void {
		fuel = fuelLimit;
		alloc = 0;
		if (booted)
			return;
		booted = true;
		initStatics();
	}

	var booted:Bool = false;

	// Invoke a script static method (its FUN node) with args already evaluated.
	function invokeFun(fun:OpNode, thisv:Dynamic, args:Array<Dynamic>):Dynamic
		return runFun(fun, new Frame(thisv), args);

	// Run a FUN body in a freshly entered frame (its parent, if any, is the captured scope).
	// Binds args by their per-arg id, meters depth, and unwraps the return signal.
	function runFun(fun:OpNode, frame:Frame, args:Array<Dynamic>):Dynamic {
		burnFuel();
		if (++depth > maxDepth) {
			depth--;
			throw new BudgetError(CallDepth, "?", {file: "?", line: 0});
		}
		// FUN ints: [type, argc, then per arg: nameId, id, captured, type, marker]. A marker==1 arg
		// carries a default-value expr; the decoder stored those as the leading kids (in arg order)
		// before the body. Apply the default when the argument is absent or null, matching Haxe's
		// optional-with-default lowering; evaluate it in the frame so it can see earlier args/this.
		var argc = fun.ints[1];
		var idx = 2;
		var defaultKid = 0;
		for (i in 0...argc) {
			var vId = fun.ints[idx + 1];
			var marker = fun.ints[idx + 4];
			var v:Dynamic = i < args.length ? args[i] : null;
			if (marker == 1) {
				var defExpr = fun.kids[defaultKid++];
				if (v == null)
					v = compile(defExpr)(frame);
			}
			frame.declare(vId, Values.conv(v, typer.typeKind(fun.ints[idx + 3])));
			idx += 5;
		}
		var body = fun.kids[fun.kids.length - 1];
		// Compiled at the first call and kept
		if (body.code == null)
			body.code = compile(body);
		var code:Frame->Dynamic = body.code;
		try {
			code(frame);
		} catch (r:ReturnSignal) {
			depth--;
			return Values.conv(r.value, typer.typeKind(fun.ints[0]));
		} catch (e:haxe.Exception) {
			depth--;
			throw e;
		}
		depth--;
		return null;
	}

	// Compile an op node to a closure over a frame. Compiled once, then executed by call.
	function compile(n:OpNode):Frame->Dynamic {
		var e = compileOp(n);
		// What a host, an array or a map hands over may be null where the module was told of a number
		return switch (n.op) {
			case "ARRAYI", "CALLSTATIC", "CALLMEMBER", "CALLTHIS", "CALLSUPER", "FLINK", "FNAME", "FTHISINST", "FTHISNAME", "FSTATIC":
				switch (n.kind) {
					case KInt: function(f):Dynamic return Values.int(e(f));
					case KFloat: function(f):Dynamic { var v:Dynamic = e(f); return v == null ? 0.0 : v; }
					case KBool: function(f):Dynamic { var v:Dynamic = e(f); return v == null ? false : v; }
					case _: e;
				}
			case _: e;
		};
	}

	static function usedLocals(n:OpNode, ids:Array<Int>):Array<Int> {
		if (n.op == "VAR" && !ids.contains(n.ints[0]))
			ids.push(n.ints[0]);
		for (k in n.kids)
			usedLocals(k, ids);
		return ids;
	}

	// An expression stored where a kind is declared
	function compileAs(n:OpNode, k:Kind):Frame->Dynamic {
		if (n.op == "NULL") {
			var v = Values.zero(k);
			return function(f) return v;
		}
		var e = compile(n);
		return n.kind == k || k == KObj || k == KVoid ? e : function(f) return Values.conv(e(f), k);
	}

	function compileOp(n:OpNode):Frame->Dynamic {
		switch (n.op) {
			case "BLOCK":
				var kids = [for (k in n.kids) compile(k)];
				return function(f) { var last:Dynamic = null; for (c in kids) last = c(f); return last; };
			case "TVARS":
				var kids = [for (k in n.kids) compile(k)];
				return function(f) { for (c in kids) c(f); return null; };
			case "VARDECLI":
				var vId = n.ints[1];
				var init = compileAs(n.kids[0], typer.typeKind(n.ints[3]));
				return function(f) { f.declare(vId, init(f)); return null; };
			case "VARDECL":
				var vId = n.ints[1];
				var v = emptyFieldDefault(typer.typeName(n.ints[3]));
				return function(f) { f.declare(vId, v); return null; };
			case "VAR":
				var vId = n.ints[0];
				return function(f) return f.get(vId);
			case "i":
				var v = n.ints[0];
				return function(f) return v;
			case "s":
				var v = strings[n.ints[0]];
				return function(f) return v;
			case "f":
				var v = Std.parseFloat(strings[n.ints[0]]);
				return function(f) return v;
			case "true": return function(f) return true;
			case "false": return function(f) return false;
			case "NULL": return function(f) return null;
			case "RETVAL":
				var e = compile(n.kids[0]);
				return function(f):Dynamic throw new ReturnSignal(e(f));
			case "RETURN":
				return function(f):Dynamic throw new ReturnSignal(null);
			case "SET":
				return compileSet(n);
			case "+=", "-=", "*=", "/=", "%=", "&=", "|=", "^=", ">>=", ">>>=", "<<=":
				return compileModify(n);
			case "++", "+++", "--", "---":
				return compileCrement(n);
			case "FUN":
				// A function literal used as a value: capture the locals it uses and return a
				// host-callable closure. Their cells are shared with the defining frame, so the closure
				// reads and mutates the enclosing locals.
				var uses = usedLocals(n, []);
				return function(f) {
					countAlloc(32);
					var captured = f.capture(uses);
					return Reflect.makeVarArgs(function(args:Array<Dynamic>):Dynamic
						return closureResult(runFun(n, new Frame(null, captured), [for (a in args) wrapHostEnum(a)])));
				};
			case "CALL":
				// Invoke a closure value (kids[0]) with the remaining kids as args.
				var fnE = compile(n.kids[0]);
				var isVar = n.kids[0].op == "VAR";
				var argcs = [for (i in 1...n.kids.length) compile(n.kids[i])];
				return function(f) {
					burnFuel();
					var fn = fnE(f);
					var args = [for (c in argcs) c(f)];
					if (fn == null && isVar)
						throw "Null Object Reference";
					if (fn == null || !Reflect.isFunction(fn))
						throw new InterpError("hxia: CALL target is not a function (a host method read as a value may be inlined/DCE'd on this target)");
					#if js
					return Reflect.callMethod(null, fn, args);
					#else
					return wrapHostEnum(Reflect.callMethod(null, fn, [for (a in args) toHostEnum(a)]));
					#end
				};
			case "CALLSTATIC":
				var typeName = types[n.ints[0]];
				var member = strings[n.ints[1]];
				// `x is T` is Std.isOfType(x, CLASSOF T). Resolve the check against the compile-time
				// type name rather than the runtime CLASSOF token: the interpreter host can present distinct
				// Class objects for one class across the neutral-static boundary, so a token-identity check is
				// unreliable, but the cppia's type name is exact.
				if (typeName == "Std" && member == "isOfType" && n.kids.length == 2 && n.kids[1].op == "CLASSOF") {
					var checkType = types[n.kids[1].ints[0]];
					var vE = compile(n.kids[0]);
					return function(f) return isOfTypeNamed(vE(f), checkType);
				}
				var argcs = [for (k in n.kids) compile(k)];
				return function(f) {
					var args = [for (c in argcs) c(f)];
					return wrapHostEnum(callStatic(typeName, member, args));
				};
			case "CALLMEMBER":
				var member = strings[n.ints[1]];
				var recv = compile(n.kids[0]);
				// Enum runtime index (gencpp emits CALLMEMBER ::hx::EnumBase.__Index). The value may be our
				// EnumValue (script enum) or a real host enum (e.g. a matched haxe.ds.Option).
				if (member == "__Index")
					return function(f) {
						var v = recv(f);
						return Std.isOfType(v, EnumValue) ? (v : EnumValue).index : Type.enumIndex(cast v);
					};
				var argcs = [for (i in 1...n.kids.length) compile(n.kids[i])];
				return function(f) {
					burnFuel();
					var obj = recv(f);
					var args = [for (c in argcs) c(f)];
					return wrapHostEnum(callMember(obj, member, args));
				};
			case "CREATEENUM":
				var name = strings[n.ints[1]];
				var etype = types[n.ints[0]];
				var argcs = [for (k in n.kids) compile(k)];
				// A host enum is wrapped in our EnumValue (tagged with its host Enum) rather than built
				// as a real host value: hxcpp miscompiles reading the index/params off a raw host-enum
				// Dynamic that reaches a switch, so the wrapper keeps that path on our representation and
				// toHostEnum rebuilds the real value at the host boundary.
				var he = tryResolveEnumHost(etype);
				if (he != null) {
					var hidx = Type.getEnumConstructs(he).indexOf(name);
					return function(f) { countAlloc(16); return mkHostEnum(he, etype, hidx, name, [for (c in argcs) c(f)]); };
				}
				var idx = enumIdxOf(n.ints[0], n.ints[1]);
				return function(f) { countAlloc(16); return mkEnum(etype, idx, name, [for (c in argcs) c(f)]); };
			case "FENUM":
				var name = strings[n.ints[1]];
				var etype = types[n.ints[0]];
				var he = tryResolveEnumHost(etype);
				if (he != null) {
					var hidx = Type.getEnumConstructs(he).indexOf(name);
					if (!hxia.HostCore.isConstant(he, name))
						return function(f) return Reflect.makeVarArgs(function(args:Array<Dynamic>) return mkHostEnum(he, etype, hidx, name, args));
					return function(f) return mkHostEnum(he, etype, hidx, name, []);
				}
				var idx = enumIdxOf(n.ints[0], n.ints[1]);
				// A parametric constructor referenced as a value (`var c = MyEnum.C`) is a factory function,
				// not the enum value; calling it later (`c(1, "x")`) builds the instance. A no-arg constructor
				// is the constant value itself.
				var se = scriptEnums.get(etype);
				if (se != null && idx < se.ctorArity.length && se.ctorArity[idx] > 0)
					return function(f) return Reflect.makeVarArgs(function(args:Array<Dynamic>) return mkEnum(etype, idx, name, args));
				return function(f) return mkEnum(etype, idx, name, []);
			case "ENUMI":
				// Extract enum-constructor parameter pi. The value may be our EnumValue or a host enum
				// value (an extractor like `isPair(_) => Some(p)` matches against a host haxe.ds.Option).
				var pi = n.ints[1];
				var e = compile(n.kids[0]);
				return function(f) {
					var v:Dynamic = e(f);
					return Std.isOfType(v, EnumValue) ? (v : EnumValue).params[pi] : Type.enumParameters(cast v)[pi];
				};
			case "CALLTHIS":
				var member = strings[n.ints[1]];
				var argcs = [for (k in n.kids) compile(k)];
				return function(f) {
					burnFuel();
					var obj = f.thisv;
					var args = [for (c in argcs) c(f)];
					return callMember(obj, member, args);
				};
			case "CALLSUPER":
				// A non-virtual call to a named super method on `this` (super.m(...)).
				var superType = types[n.ints[0]];
				var member = strings[n.ints[1]];
				var argcs = [for (k in n.kids) compile(k)];
				return function(f) {
					burnFuel();
					var args = [for (c in argcs) c(f)];
					var sc = scriptClasses.get(superType);
					var m = sc != null ? sc.lookup(member) : null;
					if (m != null)
						return invokeFun(m, f.thisv, args);
					var self:ScriptObject = f.thisv;
					return mediator.callMethod(self.error != null ? self.error : self, member, args);
				};
			case "CALLSUPERNEW":
				// Run the super constructor against the instance under construction (this).
				var superType = types[n.ints[0]];
				var argcs = [for (k in n.kids) compile(k)];
				return function(f) {
					var args = [for (c in argcs) c(f)];
					var sc = scriptClasses.get(superType);
					if (sc != null && sc.ctor != null)
						invokeFun(sc.ctor, f.thisv, args);
					else if (sc == null)
						(f.thisv : ScriptObject).error = newError(args);
					return null;
				};
			case "NEW":
				var typeName = types[n.ints[0]];
				var argcs = [for (k in n.kids) compile(k)];
				return function(f) {
					countAlloc(16);
					var args = [for (c in argcs) c(f)];
					return construct(typeName, args);
				};
			case "ADEF":
				var item = Kind.ofItem(typer.typeName(n.ints[0]));
				var argcs = [for (k in n.kids) compileAs(k, item)];
				return function(f) { countAlloc(8 + argcs.length * 8); return [for (c in argcs) c(f)]; };
			case "ARRAYI":
				var arr = compile(n.kids[0]);
				var idx = compileAs(n.kids[1], KInt);
				// Out-of-bounds reads yield null per the Haxe spec, which compile() turns into the zero of a
				// value-typed array as hxcpp does. Bounds-check explicitly to keep the interpreter
				// target-neutral.
				return function(f) {
					var a:Array<Dynamic> = arr(f);
					if (a == null)
						throw "Null Object Reference";
					var i:Int = idx(f);
					return (i >= 0 && i < a.length) ? a[i] : null;
				};
			case "FLINK", "FNAME":
				var name = strings[n.ints[1]];
				var obj = compile(n.kids[0]);
				return function(f) return getMember(obj(f), name);
			case "FTHISINST", "FTHISNAME":
				// FTHISINST is a field on `this` by instance slot; FTHISNAME is a closure/anon field
				// on `this` by name (the cpp generator's FClosure/FAnon on `this`). Both read member `name`
				// off this; getMember returns a bound method for a closure, as FClosure does.
				var name = strings[n.ints[1]];
				return function(f) return getMember(f.thisv, name);
			case "FSTATIC":
				var key = types[n.ints[0]] + "." + strings[n.ints[1]];
				var type = types[n.ints[0]], name = strings[n.ints[1]];
				return function(f) return getStatic(key, type, name);
			case "THIS":
				return function(f) return f.thisv;
			case "CLASSOF":
				// A script class resolves to its descriptor (the token used by the script-aware
				// isOfType); primitives (Int/Float/Bool/...) have no runtime Class on js, so carry
				// a marker the script-aware isOfType dispatches by name; a host class resolves to a
				// runtime Class.
				var typeName = types[n.ints[0]];
				var token:Dynamic = if (scriptClasses.exists(typeName)) scriptClasses.get(typeName);
					else if (scriptEnums.exists(typeName)) scriptEnums.get(typeName);
					else if (PrimType.isPrimitive(typeName)) PrimType.of(typeName);
					else {
						// Prefer the real host class; a meta-type with no runtime Class on this target
						// (Class/Enum on js) falls back to a name token so the type reference does not
						// fail.
						var rc = tryResolveClass(typeName);
						if (rc != null)
							hostTokenNames.set(rc, stripPath(typeName));
						rc != null ? (rc : Dynamic) : new PrimType(stripPath(typeName));
					}
				return function(f) return token;
			case "POSINFO":
				// Builds the haxe.PosInfos auto-filled for ?pos args: [file, line, class, method].
				var file = strings[n.ints[0]], line = n.ints[1], cls = strings[n.ints[2]], meth = strings[n.ints[3]];
				return function(f):Dynamic return {fileName: file, lineNumber: line, className: cls, methodName: meth};
			case "OBJDEF":
				var count = n.ints[0];
				var names = [for (i in 0...count) strings[n.ints[1 + i]]];
				var vals = [for (k in n.kids) compile(k)];
				return function(f) {
					countAlloc(16 + count * 8);
					var o:Dynamic = {};
					for (i in 0...count)
						mediator.setField(o, names[i], vals[i](f));
					return o;
				};
			case "+", "-", "*", "/", "%", "<", ">", "<=", ">=", "==", "!=", "&", "|", "^", ">>", ">>>", "<<":
				var l = compile(n.kids[0]);
				var r = compile(n.kids[1]);
				var fn = binop(n.op, n.kids[0], n.kids[1]);
				return function(f) return fn(l(f), r(f));
			case "&&":
				var l = compile(n.kids[0]);
				var r = compile(n.kids[1]);
				return function(f):Dynamic return (l(f) : Bool) && (r(f) : Bool);
			case "||":
				var l = compile(n.kids[0]);
				var r = compile(n.kids[1]);
				return function(f):Dynamic return (l(f) : Bool) || (r(f) : Bool);
			case "!":
				var e = compile(n.kids[0]);
				return function(f):Dynamic return !(e(f) : Bool);
			case "NEG":
				var e = compile(n.kids[0]);
				if (n.kind == KInt)
					return function(f):Dynamic return Values.ints("-", 0, e(f));
				return function(f):Dynamic return -Values.float(e(f));
			case "IF":
				var c = compile(n.kids[0]);
				var t = compile(n.kids[1]);
				return function(f):Dynamic { if ((c(f) : Bool)) t(f); return null; };
			case "IFELSE":
				var c = compile(n.kids[0]);
				var t = compile(n.kids[1]);
				var e = compile(n.kids[2]);
				return function(f):Dynamic return (c(f) : Bool) ? t(f) : e(f);
			case "WHILE":
				var normal = n.ints[0] == 1;
				var c = compile(n.kids[0]);
				var b = compile(n.kids[1]);
				return function(f):Dynamic {
					// Break exits the whole loop (caught here); continue skips an iteration (caught per-iteration
					// in loopBody).
					try {
						if (normal) { while ((c(f) : Bool)) { burnFuel(); loopBody(b, f); } }
						else { do { burnFuel(); loopBody(b, f); } while ((c(f) : Bool)); }
					} catch (_:BreakSignal) {}
					return null;
				};
			case "BREAK":
				return function(f):Dynamic throw BreakSignal.INSTANCE;
			case "CONTINUE":
				return function(f):Dynamic throw ContinueSignal.INSTANCE;
			case "SWITCH":
				return compileSwitch(n);
			case "TRY":
				return compileTry(n);
			case "THROW":
				var e = compile(n.kids[0]);
				return function(f):Dynamic {
					var v:Dynamic = e(f);
					// A host exception travels as itself, for the host to catch
					if (Std.isOfType(v, haxe.Exception))
						throw (v : haxe.Exception);
					throw new ScriptThrow(v);
				};
			// Type coercions: identity on a dynamic shared heap (the value already is the host value; the
			// writer's cast/interface wrappers carry no runtime representation here).
			case "CAST", "TOINTERFACE", "TOINTERFACEARRAY", "TODATAARRAY", "TODYNARRAY":
				return compile(n.kids[0]);
			case "TCAST":
				// A checked cast `cast(e, T)` (gencpp IaTCast, unlike the auto CAST) throws on a bad
				// cast. Enforce it only where the interpreter can decide confidently: a script object
				// cast to a registered script class/interface (interface-aware via scriptClassImplements).
				// The check is a plain method, not an inline closure, to avoid an hxcpp miscompile of a
				// value passing through an extra closure layer. Host-value casts stay identity.
				var rawType = types[n.ints[0]];
				var e = compile(n.kids[0]);
				return function(f) return checkedCast(e(f), rawType);
			case "ISNULL":
				var e = compile(n.kids[0]);
				return function(f):Dynamic return e(f) == null;
			case "NOTNULL":
				// The writer emits NOTNULL for `e != null` (gencpp IaNotNull), a boolean. It is
				// truthy in a condition either way, but must yield an actual Bool when the result
				// is used as a value (e.g. the inlined ListIterator it.hasNext()).
				var e = compile(n.kids[0]);
				return function(f):Dynamic return e(f) != null;
			case "~":
				var e = compileAs(n.kids[0], KInt);
				return function(f):Dynamic return ~(e(f) : Int);
			case "CASTINT":
				return compileAs(n.kids[0], KInt);
			case "CASTBOOL":
				return compileAs(n.kids[0], KBool);
			case "CALLGLOBAL":
				var name = strings[n.ints[0]];
				if (!hxia.Globals.has(name, n.kids.length))
					throw new InterpError("the global function '" + name + "' is not one a script can call here");
				var argcs = [for (i in 0...n.kids.length) i == 0 ? compile(n.kids[i]) : compileAs(n.kids[i], hxia.Globals.argKind(name, i))];
				return function(f) return hxia.Globals.call(name, [for (c in argcs) c(f)]);
			case _:
				throw new InterpError("unimplemented op '" + n.op + "'");
		}
	}

	// SWITCH ints=[caseCount, hasDefault, nValues per case...]; kids=[cond, (values, body) per
	// case, optional default]. Guards are already lowered to IFs inside the case bodies.
	// Checked-cast enforcement (see the TCAST arm). A number, a Bool and a String are told apart by the
	// value itself, a script class by its descriptor. A host class counts when the application exposed
	// it; any other type (an interface of the module, a class of the std) passes through, since host
	// isOfType is unreliable across the neutral-static seam. Null is of every type.
	function checkedCast(v:Dynamic, rawType:String):Dynamic {
		if (Values.fits(v, Kind.ofType(rawType)) && (v == null || castFits(v, rawType)))
			return v == null ? Values.zero(Kind.ofType(rawType)) : v;
		throw new ScriptThrow("Cannot cast to " + hxia.HostCore.typeName(rawType));
	}

	function castFits(v:Dynamic, rawType:String):Bool {
		var sc = scriptClasses.get(rawType);
		var known = hxia.HostCore.testsCast(registry, rawType, sc != null, sc != null && sc.isInterface, Std.isOfType(v, ScriptObject));
		return !known || isOfTypeNamed(v, rawType);
	}

	function compileSwitch(n:OpNode):Frame->Dynamic {
		var caseCount = n.ints[0];
		var hasDefault = n.ints[1] == 1;
		var cond = compile(n.kids[0]);
		var ki = 1;
		var cases:Array<{vals:Array<Frame->Dynamic>, same:Array<(Dynamic, Dynamic)->Dynamic>, body:Frame->Dynamic}> = [];
		for (ci in 0...caseCount) {
			var nv = n.ints[2 + ci];
			var same = [for (i in 0...nv) binop("==", n.kids[0], n.kids[ki + i])];
			var vals = [for (_ in 0...nv) compile(n.kids[ki++])];
			var body = compile(n.kids[ki++]);
			cases.push({vals: vals, same: same, body: body});
		}
		var def = hasDefault ? compile(n.kids[ki++]) : null;
		return function(f):Dynamic {
			var cv:Dynamic = cond(f);
			for (c in cases)
				for (i in 0...c.vals.length)
					if (c.same[i](cv, c.vals[i](f)))
						return c.body(f);
			return def != null ? def(f) : null;
		};
	}

	// TRY ints=[count, per catch: nameId id captured type]; kids=[block, catch bodies].
	// First-catch binding (single typed catch is the common case; multi-type matching is a
	// refinement). ReturnSignal and BudgetError are not ScriptThrow, so they propagate.
	function compileTry(n:OpNode):Frame->Dynamic {
		var block = compile(n.kids[0]);
		var count = n.ints[0];
		var catches:Array<{vId:Int, type:String, body:Frame->Dynamic}> = [];
		for (ci in 0...count) {
			var vId = n.ints[1 + ci * 4 + 1];
			var typeId = n.ints[1 + ci * 4 + 3];
			var type = (typeId >= 0 && typeId < types.length) ? types[typeId] : "Dynamic";
			catches.push({vId: vId, type: type, body: compile(n.kids[1 + ci])});
		}
		return function(f):Dynamic {
			var raw:Dynamic;
			var isValue:Bool;
			try {
				return block(f);
			} catch (e:haxe.Exception) {
				// Control-flow signals and the budget meter must flow past a catch untouched.
				if (Std.isOfType(e, ReturnSignal) || Std.isOfType(e, BreakSignal)
					|| Std.isOfType(e, ContinueSignal) || Std.isOfType(e, BudgetError))
					throw e;
				// A script `throw` or a value thrown by a binding (wrapped in ValueException) unwraps to
				// the raw value; any other haxe.Exception is a real exception object.
				if (Std.isOfType(e, ScriptThrow)) { raw = (cast e : ScriptThrow).value; isValue = !isExceptionValue(raw); }
				else if (Std.isOfType(e, haxe.ValueException)) { raw = (cast e : haxe.ValueException).value; isValue = true; }
				else { raw = e; isValue = false; }
			} catch (e:Dynamic) {
				// A raw non-haxe.Exception host throw (e.g. `throw "Overflow"`).
				raw = e; isValue = true;
			}
			return dispatchCatch(f, catches, raw, isValue);
		};
	}

	// Pick the first catch clause whose declared type matches the thrown thing, shape the bound
	// value to that type (a raw value stays raw for a value/Dynamic catch, but is wrapped in a
	// ValueException when caught as Exception/ValueException so e.value/e.message work), run it.
	// A thrown thing is an "exception" (not a value that catch(e:ValueException) matches) if it is a
	// real host haxe.Exception or a script class whose super chain reaches haxe.Exception.
	function isExceptionValue(v:Dynamic):Bool {
		if (v == null)
			return false;
		if (Std.isOfType(v, haxe.Exception))
			return true;
		if (Std.isOfType(v, ScriptObject)) {
			var c = (v : ScriptObject).cls;
			while (c != null) {
				if (c.name == "haxe.Exception" || c.superName == "haxe.Exception")
					return true;
				c = c.superClass;
			}
		}
		return false;
	}

	function dispatchCatch(f:Frame, catches:Array<{vId:Int, type:String, body:Frame->Dynamic}>, raw:Dynamic, isValue:Bool):Dynamic {
		// The compiler lowers a try to [typed clauses..., a ValueException clause that unwraps and
		// re-tests, a Dynamic wildcard]. The ValueException clause exists to serve the value-typed
		// catches: its body rethrows when its inner test fails, so a raw value must not be captured there
		// when a later wildcard clause is present - the wildcard is where it belongs.
		for (ci in 0...catches.length) {
			var c = catches[ci];
			var name = stripPath(c.type);
			var wildcardAfter = false;
			for (cj in (ci + 1)...catches.length)
				if (stripPath(catches[cj].type) == "Dynamic")
					wildcardAfter = true;
			var match = switch (name) {
				case "Dynamic": true;
				case "haxe.Exception" | "Exception": true;
				case "haxe.ValueException" | "ValueException": isValue && !wildcardAfter;
				case _: isOfTypeNamed(raw, c.type);
			};
			if (match) {
				var bound:Dynamic = switch (name) {
					case "haxe.Exception" | "Exception" | "haxe.ValueException" | "ValueException":
						isValue ? new haxe.ValueException(raw) : raw;
					case _: raw;
				};
				f.declare(c.vId, bound);
				return c.body(f);
			}
		}
		// No clause matched: rethrow so an outer try (or the host) sees it.
		if (Std.isOfType(raw, haxe.Exception))
			throw (raw : haxe.Exception);
		throw new ScriptThrow(raw);
	}

	static inline function loopBody(b:Frame->Dynamic, f:Frame):Void {
		try b(f) catch (_:ContinueSignal) {}
	}

	function compileSet(n:OpNode):Frame->Dynamic {
		var lv = n.kids[0];
		var rhs = compileAs(n.kids[1], lv.kind);
		switch (lv.op) {
			case "VAR":
				var vId = lv.ints[0];
				return function(f) { var v = rhs(f); f.assign(vId, v); return v; };
			case "ARRAYI":
				var arrKid = lv.kids[0];
				var idx = compile(lv.kids[1]);
				// A store the cppia inlines from Bytes.set is `<recv>.b[i] = v`; mask it to 0..255 as a
				// native byte array would clamp it. Gate on a runtime type check of the receiver (not an
				// array-identity map, which is unreliable on cpp) so only a real NeutralBytes store masks.
				if ((arrKid.op == "FLINK" || arrKid.op == "FNAME") && strings[arrKid.ints[1]] == "b") {
					var recv = compile(arrKid.kids[0]);
					return function(f) {
						var r = recv(f);
						var a:Array<Dynamic> = getMember(r, "b");
						var i:Int = idx(f);
						var v = rhs(f);
						a[i] = Std.isOfType(r, NeutralBytes) ? ((v : Int) & 0xFF) : v;
						return v;
					};
				}
				var arr = compile(arrKid);
				// Haxe evaluates `a[i] = v` left to right: array, then index, then value. Evaluating rhs
				// first flips the order and breaks side-effecting subexpressions like `a[x++] = x++`.
				return function(f) { var a:Array<Dynamic> = arr(f); var i:Int = idx(f); var v = rhs(f); a[i] = v; return v; };
			case "FLINK", "FNAME", "FTHISINST":
				var name = strings[lv.ints[1]];
				var obj = lv.op == "FTHISINST" ? null : compile(lv.kids[0]);
				return function(f) {
					var v = rhs(f);
					setMember(obj != null ? obj(f) : f.thisv, name, v);
					return v;
				};
			case "FSTATIC":
				var key = types[lv.ints[0]] + "." + strings[lv.ints[1]];
				var type = types[lv.ints[0]], name = strings[lv.ints[1]];
				return function(f) { var v = rhs(f); setStatic(key, type, name, v); return v; };
			case _:
				throw new InterpError("unimplemented SET lvalue '" + lv.op + "'");
		}
	}

	// Where a value is stored, as a pair of a reader and a writer over the parts that name it. Each part
	// runs once, so `a[i++] += 1` steps i once.
	function place(lv:OpNode):{parts:Frame->Array<Dynamic>, read:(Frame, Array<Dynamic>)->Dynamic, write:(Frame, Array<Dynamic>, Dynamic)->Void} {
		static final none:Array<Dynamic> = [];
		switch (lv.op) {
			case "VAR":
				var vId = lv.ints[0];
				return {parts: function(_) return none, read: function(f, _) return f.get(vId), write: function(f, _, v) f.assign(vId, v)};
			case "ARRAYI":
				var arr = compile(lv.kids[0]);
				var idx = compileAs(lv.kids[1], KInt);
				return {
					parts: function(f) {
						var a:Dynamic = arr(f);
						if (a == null)
							throw "Null Object Reference";
						return [a, idx(f)];
					},
					read: function(_, p) return (p[0] : Array<Dynamic>)[p[1]],
					write: function(_, p, v) (p[0] : Array<Dynamic>)[p[1]] = v
				};
			case "FLINK", "FNAME", "FTHISINST", "FTHISNAME":
				var name = strings[lv.ints[1]];
				var obj = lv.op == "FLINK" || lv.op == "FNAME" ? compile(lv.kids[0]) : function(f:Frame) return f.thisv;
				return {
					parts: function(f) return [obj(f)],
					read: function(_, p) return getMember(p[0], name),
					write: function(_, p, v) setMember(p[0], name, v)
				};
			case "FSTATIC":
				var type = types[lv.ints[0]], name = strings[lv.ints[1]], key = type + "." + name;
				return {
					parts: function(_) return none,
					read: function(_, _) return getStatic(key, type, name),
					write: function(_, _, v) setStatic(key, type, name, v)
				};
			case _:
				throw new InterpError("unimplemented modify lvalue '" + lv.op + "'");
		}
	}

	// A compound assignment "<op>=": read, apply the base op, store.
	function compileModify(n:OpNode):Frame->Dynamic {
		var lv = n.kids[0];
		var at = place(lv);
		var rhs = compile(n.kids[1]);
		var op = n.op.substr(0, n.op.length - 1);
		var fn = binop(op, lv, n.kids[1]);
		var k = lv.kind, same = Kind.resultOf(op, k, n.kids[1].kind) == k;
		return function(f) {
			var p = at.parts(f);
			var nv:Dynamic = fn(at.read(f, p), rhs(f));
			if (!same)
				nv = Values.conv(nv, k);
			at.write(f, p, nv);
			return nv;
		};
	}

	// ++/-- (prefix return new) and +++/--- (postfix return old).
	function compileCrement(n:OpNode):Frame->Dynamic {
		var lv = n.kids[0];
		var at = place(lv);
		var delta = (n.op == "++" || n.op == "+++") ? 1 : -1;
		var post = n.op.length == 3;
		var isInt = lv.kind == KInt;
		return function(f) {
			var p = at.parts(f);
			var old:Dynamic = at.read(f, p);
			if (old == null)
				old = 0;
			var nv:Dynamic = isInt ? Values.ints("+", old, delta) : Values.add(old, delta);
			at.write(f, p, nv);
			return post ? old : nv;
		};
	}

	function callStatic(type:String, member:String, args:Array<Dynamic>):Dynamic {
		// A neutral-static type (Math, haxe.Json, haxe.format.JsonParser, ...) is std we provide
		// natively; the cppia may still carry a decl copy of it as DCE fallout, but interpreting
		// that copy would re-run inlined internals (e.g. JsonParser's `str.cca(pos)`) that are not
		// reflectively callable. Prefer the host binding by skipping the script decl for such types.
		if (registry.neutralStaticClass(type) == null) {
			var fun = scriptStatics.get(type + "." + member);
			if (fun != null)
				return invokeFun(fun, null, args);
		}
		// isOfType must understand script classes: their instances are all the same host class,
		// so a host check cannot tell them apart; dispatch on the ScriptObject's descriptor.
		if (type == "Std" && member == "isOfType")
			return scriptIsOfType(args[0], args[1]);
		// Downcast/instance are a checked cast: return the value if it is of the type, else null. The
		// host version does `v instanceof cl`, which throws when cl is a ScriptClass descriptor or a js
		// interface marker; route it through the script-aware check.
		if (type == "Std" && (member == "downcast" || member == "instance"))
			return scriptIsOfType(args[0], args[1]) ? args[0] : null;
		// Script-level Reflect goes through the same mediated seam, so it cannot bypass the
		// policy that gates direct member access.
		// haxe.rtti.Meta reads the compiler-generated __meta__ static of a class/enum: getType returns
		// its `obj` sub-object (type-level metadata), getFields its `fields`, getStatics its `statics`.
		// Reflect.field already reaches the __meta__ static for a script type; missing metadata is {}.
		if (type == "haxe.rtti.Meta") {
			// getMeta returns the whole __meta__ static; getType/getFields/getStatics (inline on cpp,
			// so usually reached only via the inlined getMeta call) extract obj/fields/statics from it.
			if (member == "getMeta")
				return (args[0] == null) ? null
					: (Std.isOfType(args[0], ScriptClass) ? staticGet(args[0], "__meta__", false) : getMember(args[0], "__meta__"));
			var which = switch (member) {
				case "getType": "obj";
				case "getFields": "fields";
				case "getStatics": "statics";
				case _: null;
			};
			if (which != null) {
				var meta = (args[0] == null) ? null
					: (Std.isOfType(args[0], ScriptClass) ? staticGet(args[0], "__meta__", false) : getMember(args[0], "__meta__"));
				if (meta == null)
					return {};
				var sub = getMember(meta, which);
				return sub == null ? {} : sub;
			}
		}
		if (type == "Reflect") {
			// Script-value cases are the shared WorldReflect policy (the same code runs on T1);
			// host-value cases keep this tier's seams below.
			var handled = hxia.WorldReflect.reflect(this, member, args);
			if (handled != hxia.WorldReflect.NotHandled)
				return handled;
			switch (member) {
				case "field": return getMember(args[0], args[1]);
				case "setField": setMember(args[0], args[1], args[2]); return null;
				case "getProperty": return getMember(args[0], args[1]);
				case "setProperty": setMember(args[0], args[1], args[2]); return null;
				case "fields": return mediator.fields(args[0]);
				case "hasField": return Reflect.hasField(args[0], args[1]);
				case _:
			}
		}
		// Type reflection must understand script classes and enums (they are not host types).
		if (type == "Type") {
			var handled = hxia.WorldReflect.type(this, member, args);
			if (handled != hxia.WorldReflect.NotHandled)
				return handled;
		}
		// The host would wrap an instance of a script's own exception class as a mere value
		if (type == "haxe.Exception" && (member == "caught" || member == "thrown") && isExceptionValue(args[0]))
			return args[0];
		return hxia.HostCore.callStaticTail(registry, mediator, type, member, hostArgs(type, args));
	}

	// A new instance before its constructor runs: every field holds its type's zero
	function blank(sc:ScriptClass):ScriptObject {
		var root = sc;
		while (root.superClass != null)
			root = root.superClass;
		if (root.superName != null && root.superName != "haxe.Exception")
			hxia.HostCore.refuseSuper(sc.name, root.superName);
		var so = new ScriptObject(sc);
		function zeros(c:ScriptClass):Void {
			if (c.superClass != null)
				zeros(c.superClass);
			for (v in c.instanceVars)
				so.fields.set(v, emptyFieldDefault(c.instanceVarTypes.get(v)));
		}
		zeros(sc);
		return so;
	}

	// The exception behind a script class that extends haxe.Exception
	function newError(args:Array<Dynamic>):haxe.Exception {
		var before:Dynamic = args[1];
		if (Std.isOfType(before, ScriptObject))
			before = (before : ScriptObject).error;
		return hxia.HostCore.newError(args[0], before);
	}

	// What an instance prints as: its own toString, or like any hxcpp object its class's name
	public function print(so:ScriptObject):String {
		var m = so.cls.lookup("toString");
		if (m != null)
			return invokeFun(m, so, []);
		return so.error != null ? so.error.toString() : so.cls.name;
	}

	function instantiate(sc:ScriptClass, args:Array<Dynamic>):Dynamic {
		var so = blank(sc);
		if (sc.ctor != null)
			invokeFun(sc.ctor, so, args != null ? args : []);
		return so;
	}

	// Build a script enum value, returning the canonical singleton for a no-argument constructor
	// so reference equality matches Haxe (Serializer/Unserializer and `==` both rely on this).
	public function mkEnum(enumType:String, index:Int, ctor:String, params:Array<Dynamic>):EnumValue {
		if (params.length == 0) {
			var key = enumType + "." + ctor;
			var s = enumSingletons.get(key);
			if (s == null) {
				s = new EnumValue(index, ctor, [], enumType);
				enumSingletons.set(key, s);
			}
			return s;
		}
		return new EnumValue(index, ctor, params, enumType);
	}

	function mkHostEnum(he:Enum<Dynamic>, enumType:String, index:Int, ctor:String, params:Array<Dynamic>):Dynamic {
		// The wrapper is there for hxcpp (see EnumValue). On js a host enum value is itself on both sides,
		// so it also crosses inside an array, an object or a closure's result.
		#if js
		return Type.createEnum(he, ctor, params);
		#else
		if (params.length == 0) {
			var key = enumType + "." + ctor;
			var s = enumSingletons.get(key);
			if (s == null) {
				s = new EnumValue(index, ctor, [], enumType, he);
				enumSingletons.set(key, s);
			}
			return s;
		}
		return new EnumValue(index, ctor, params, enumType, he);
		#end
	}

	// Materialize a real host enum from our wrapper (recursively, so nested host enums in params
	// convert too). Non-wrapper values pass through unchanged.
	function toHostEnum(v:Dynamic):Dynamic {
		if (Std.isOfType(v, EnumValue)) {
			var ev:EnumValue = v;
			if (ev.hostEnum != null)
				return Type.createEnum(ev.hostEnum, ev.name, [for (p in ev.params) toHostEnum(p)]);
		}
		return v;
	}

	// A closure may be called by the host, so its result leaves as the host knows it and a CALL op wraps
	// it again: hxcpp ends the program over a wrapper where it expects the enum.
	inline function closureResult(v:Dynamic):Dynamic
		return #if js v #else toHostEnum(v) #end;

	// The arguments of a call into one of the application's own types, which knows nothing of the wrapper.
	// The neutral std keeps it: a value put in an Array or a Map has to come out as it went in.
	function hostArgs(type:String, args:Array<Dynamic>):Array<Dynamic>
		#if js
		return args;
		#else
		return registry.exposes(type) ? [for (a in args) toHostEnum(a)] : args;
		#end

	static function hostTypeOf(v:Dynamic):String {
		#if js
		return "";
		#else
		var c = Type.getClass(v);
		return c == null ? "" : Type.getClassName(c);
		#end
	}

	// Wrap a host enum value RETURNED from a host call (e.g. Type.typeof -> ValueType) in our
	// EnumValue, so a script `switch` on it uses our representation - hxcpp miscompiles reading the
	// index off a raw host-enum Dynamic that reaches a switch through the interpreter. Safe here at
	// the return boundary (Type.enumIndex works outside a switch). Non-enum values pass through; our
	// own EnumValue is left as-is. No-arg ctors share the singleton so they == a script-built one.
	function wrapHostEnum(v:Dynamic):Dynamic {
		#if js
		return v;
		#end
		if (v != null && !Std.isOfType(v, EnumValue) && Reflect.isEnumValue(v)) {
			var he = Type.getEnum(v);
			return mkHostEnum(he, Type.getEnumName(he), Type.enumIndex(v), Type.enumConstructor(v),
				[for (p in Type.enumParameters(v)) wrapHostEnum(p)]);
		}
		return v;
	}

	// Serialization must be script-aware: the host Serializer/Unserializer reflect internally
	// and cannot see script classes/enums. Bind them to the shims, which reconstruct script
	// values via this interpreter's descriptors. Wired here (not in NeutralStd) because the
	// script tables are only known after index().
	function installSerialization():Void {
		NeutralSerializer.install(registry, this);
	}

	// ---- hxia.ScriptWorld: the tier-neutral script-value surface, answered with the interpreter's
	// descriptors. Shared host policy (the script-aware serializer today) programs against this.
	public function isInstance(v:Dynamic):Bool
		return Std.isOfType(v, ScriptObject);

	public function instanceClassName(v:Dynamic):String
		return (v : ScriptObject).cls.name;

	public function instanceFieldNames(v:Dynamic):Array<String>
		return [for (k in (v : ScriptObject).fields.keys()) k];

	public function getInstanceField(v:Dynamic, name:String):Dynamic
		return (v : ScriptObject).fields.get(name);

	public function setInstanceField(v:Dynamic, name:String, value:Dynamic):Void
		(v : ScriptObject).fields.set(name, value);

	public function hasClass(name:String):Bool
		return scriptClasses.exists(name);

	public function createEmpty(name:String):Dynamic
		return new ScriptObject(scriptClasses.get(name));

	public function isEnumVal(v:Dynamic):Bool
		return Std.isOfType(v, EnumValue);

	public function enumTypeName(v:Dynamic):String
		return (v : EnumValue).enumType;

	public function enumIndex(v:Dynamic):Int
		return (v : EnumValue).index;

	public function enumCtor(v:Dynamic):String
		return (v : EnumValue).name;

	public function enumParams(v:Dynamic):Array<Dynamic>
		return (v : EnumValue).params;

	public function hasEnum(name:String):Bool
		return scriptEnums.exists(name);

	public function ctorIndexOf(name:String, ctor:String):Int
		return scriptEnums.get(name).indexOf(ctor);

	public function ctorNameOf(name:String, index:Int):String
		return scriptEnums.get(name).ctorNames[index];

	public function newEnum(name:String, index:Int, ctor:String, params:Array<Dynamic>):Dynamic
		return mkEnum(name, index, ctor, params);

	public function isClassToken(v:Dynamic):Bool
		return Std.isOfType(v, ScriptClass);

	public function isEnumToken(v:Dynamic):Bool
		return Std.isOfType(v, ScriptEnum);

	public function tokenName(v:Dynamic):String
		return Std.isOfType(v, ScriptClass) ? (v : ScriptClass).name : (v : ScriptEnum).name;

	public function classToken(name:String):Dynamic
		return scriptClasses.get(name);

	public function enumToken(name:String):Dynamic
		return scriptEnums.get(name);

	public function memberRead(v:Dynamic, name:String):Dynamic
		return getMember(v, name);

	public function memberWrite(v:Dynamic, name:String, value:Dynamic):Void
		setMember(v, name, value);

	public function hasInstanceField(v:Dynamic, name:String):Bool {
		var so:ScriptObject = v;
		return so.fields.exists(name) || so.cls.lookup(name) != null;
	}

	public function accessor(v:Dynamic, name:String):Null<Array<Dynamic>->Dynamic> {
		var fun = (v : ScriptObject).cls.lookup(name);
		if (fun == null)
			return null;
		return function(args) return invokeFun(fun, v, args);
	}

	public function staticRead(name:String, field:String, prop:Bool):Dynamic
		return staticGet(scriptClasses.get(name), field, prop);

	public function staticWrite(name:String, field:String, value:Dynamic, prop:Bool):Void
		staticSet(scriptClasses.get(name), field, value, prop);

	public function superClassName(name:String):Null<String> {
		var sup = scriptClasses.get(name).superClass;
		return sup == null ? null : sup.name;
	}

	public function classInstanceFields(name:String):Array<String>
		return scriptClasses.get(name).instanceFields();

	public function classStaticFields(name:String):Array<String>
		return scriptClasses.get(name).staticFields.copy();

	public function createInstance(name:String, args:Array<Dynamic>):Dynamic
		return instantiate(scriptClasses.get(name), args);

	public function createDefaulted(name:String):Dynamic {
		return blank(scriptClasses.get(name));
	}

	public function enumCtorNames(name:String):Array<String>
		return scriptEnums.get(name).ctorNames.copy();

	public function ctorArityOf(name:String, index:Int):Int
		return scriptEnums.get(name).ctorArity[index];

	public function enumHostToken(v:Dynamic):Null<Enum<Dynamic>>
		return (v : EnumValue).hostEnum;

	public function newHostEnum(he:Enum<Dynamic>, name:String, index:Int, ctor:String, params:Array<Dynamic>):Dynamic
		return mkHostEnum(he, name, index, ctor, params);

	public function isPrimToken(v:Dynamic):Bool
		return Std.isOfType(v, PrimType);

	public function primTokenName(v:Dynamic):String
		return (v : PrimType).name;

	// Bind haxe.Resource to the cppia's own embedded resources (from the RESOURCES tail), keyed by
	// name resolved against the string table. The host's haxe.Resource sees the interpreter binary's
	// resources, not the script's, so these must be served from the module, not reflected on the host.
	function installResources():Void {
		var byName = new Map<String, haxe.io.Bytes>();
		for (res in tree.resources)
			byName.set(strings[res.nameId], res.data);
		var names = [for (n in byName.keys()) n];
		registry.bindStatic("haxe.Resource", "listNames", function(_) return names.copy());
		registry.bindStatic("haxe.Resource", "getString", function(a) {
			var b = byName.get(a[0]);
			return b == null ? null : b.getString(0, b.length);
		});
		registry.bindStatic("haxe.Resource", "getBytes", function(a) {
			var b = byName.get(a[0]);
			return b == null ? null : NeutralBytes.fromHost(b);
		});
	}

	// `x is T` resolved against the compile-time type name (from CLASSOF), which is exact even
	// when the runtime Class object is unreliable across the neutral-static boundary.
	public function isOfTypeNamed(v:Dynamic, rawType:String):Bool {
		var name = hxia.HostCore.typeName(rawType);
		if (name == "Dynamic")
			return true;
		// Dispatch on the value's world first: a std class (e.g. haxe.ds.List) may be embedded in the
		// cppia as a decl and thus present in scriptClasses, but a host value must still be checked as a
		// host type, and a script value is never a host-class instance.
		if (Std.isOfType(v, ScriptObject))
			return scriptClassImplements((v : ScriptObject).cls, stripPath(rawType));
		if (Std.isOfType(v, EnumValue))
			return scriptEnums.exists(rawType) && (v : EnumValue).enumType == rawType;
		var shim = hxia.HostCore.shimTypeNames(v);
		if (shim != null)
			return shim.indexOf(name) >= 0;
		if (PrimType.isPrimitive(name))
			return new PrimType(name).matches(v);
		if (Reflect.isEnumValue(v)) {
			var he = tryResolveEnumHost(rawType);
			return he != null && Type.getEnum(v) == he;
		}
		// A host value: prefer real Class identity, then a name comparison up the super chain
		// (handles the fragmented-Class case and unqualified typedef names like `List`).
		var rc = tryResolveClass(rawType);
		if (rc != null && Std.isOfType(v, rc))
			return true;
		return PrimType.nameInChain(v, name);
	}

	// isOfType that spans both worlds - the shared dispatch (WorldReflect.isOfType) over this
	// tier's tokens.
	function scriptIsOfType(v:Dynamic, token:Dynamic):Bool
		return hxia.WorldReflect.isOfType(this, v, token);

	public function instanceIsOfClass(v:Dynamic, className:String):Bool
		return scriptClassImplements((v : ScriptObject).cls, className);

	// The host-token leaf: a shim answers for the type it stands in for, then real Class
	// identity, then a name comparison up the super chain - the host can hand out distinct
	// Class objects for the same class across the neutral-static boundary (e.g. Lambda.list(x)
	// vs new List() both haxe.ds.List), so a direct isOfType can miss.
	public function hostIsOfType(v:Dynamic, token:Dynamic):Bool {
		if (Std.isOfType(v, NeutralBytes))
			return token == haxe.io.Bytes;
		if (Std.isOfType(v, NeutralStringBuf))
			return token == StringBuf;
		if (Std.isOfType(v, NeutralList))
			return token == haxe.ds.List;
		if (Std.isOfType(v, NeutralBytesBuffer))
			return token == haxe.io.BytesBuffer;
		if (Std.isOfType(v, token))
			return true;
		return sameByName(v, token);
	}

	// Does script class `c` (or an ancestor) extend/implement a type named `targetName`? Walks the
	// super chain and, transitively, the interface lists (an interface may extend other interfaces,
	// each its own ScriptClass), so a checked cast / `is` against an interface holds.
	function scriptClassImplements(c:ScriptClass, targetName:String):Bool {
		var seen = new Map<String, Bool>();
		var stack = [c];
		while (stack.length > 0) {
			var k = stack.pop();
			if (k == null || seen.exists(k.name))
				continue;
			seen.set(k.name, true);
			if (k.name == targetName || k.superName == targetName)
				return true;
			if (k.superClass != null)
				stack.push(k.superClass);
			for (i in k.interfaces) {
				if (i == targetName)
					return true;
				var ic = scriptClasses.get(i);
				if (ic != null)
					stack.push(ic);
			}
		}
		return false;
	}

	function sameByName(v:Dynamic, token:Dynamic):Bool {
		if (v == null)
			return false;
		// Prefer the name CLASSOF built the token from (reliable across the neutral-static
		// boundary); fall back to the runtime class name.
		var wanted:String = hostTokenNames.get(token);
		if (wanted == null)
			wanted = try Type.getClassName(token) catch (_:Dynamic) null;
		if (wanted == null)
			return false;
		var c = Type.getClass(v);
		while (c != null) {
			if (Type.getClassName(c) == wanted)
				return true;
			c = Type.getSuperClass(c);
		}
		return false;
	}

	function construct(type:String, args:Array<Dynamic>):Dynamic {
		var sc = scriptClasses.get(type);
		if (sc != null) {
			return instantiate(sc, args);
		}
		return hxia.HostCore.construct(registry, type, hostArgs(type, args));
	}

	// Member access that understands script instances: a ScriptObject stores its fields in a
	// map and dispatches methods through its class descriptor; everything else falls through
	// to the mediated host seam (the capability boundary).
	function getMember(obj:Dynamic, name:String):Dynamic {
		// Reading a field on null throws in Haxe on every target; the differential's native/cpp both
		// do, so a lenient null read here would diverge (e.g. `try nf.s catch "NPE"` never catching).
		if (obj == null)
			throw "Null Object Reference";
		// A field read off a class TOKEN is a static access (e.g. the inlined haxe.rtti.Meta.getType
		// reads `cls.__meta__` directly); route it to the script class's static store.
		if (Std.isOfType(obj, ScriptClass))
			return staticGet(obj, name, false);
		// An enum token exposes only its compiler-generated __meta__ (haxe.rtti.Meta), evaluated once.
		if (Std.isOfType(obj, ScriptEnum)) {
			var se:ScriptEnum = obj;
			if (name == "__meta__") {
				if (se.meta == null && se.metaExpr != null)
					se.meta = compile(se.metaExpr)(new Frame());
				return se.meta;
			}
		}
		if (Std.isOfType(obj, ScriptObject)) {
			var so:ScriptObject = obj;
			if (so.fields.exists(name))
				return so.fields.get(name);
			// Reading a method as a value yields a bound closure (so Reflect.field(obj, method)
			// and `obj.method` used as a value both work); cache it so repeated reads return the
			// same closure and Reflect.compareMethods can compare them.
			if (so.bound.exists(name))
				return so.bound.get(name);
			var m = so.cls.lookup(name);
			if (m != null) {
				var closure = Reflect.makeVarArgs(function(args:Array<Dynamic>) return invokeFun(m, so, args));
				so.bound.set(name, closure);
				return closure;
			}
			return so.error != null ? mediator.getField(so.error, name) : null;
		}
		// A registry-bound method read as a value resolves to a bound closure (reliable when the
		// host method has no reflective field, e.g. inline iterator methods on js).
		var mv = mediator.methodValue(obj, name);
		if (mv != null)
			return mv;
		var v = mediator.getField(obj, name);
		// Reading `o.method` yields a bound closure in Haxe; host reflection (js) returns the
		// method unbound, so calling it later would lose `this`. Rebind to the receiver. This
		// is what makes `for (x in it)` work: the loop reads it.hasNext/it.next as closures.
		if (Reflect.isFunction(v))
			return Reflect.makeVarArgs(function(args:Array<Dynamic>) return mediator.callMethod(obj, name, args));
		return v;
	}

	function setMember(obj:Dynamic, name:String, v:Dynamic):Void {
		if (obj == null)
			throw "Null Object Reference";
		if (Std.isOfType(obj, ScriptObject))
			(obj : ScriptObject).fields.set(name, v);
		else
			mediator.setField(obj, name, hostArgs(hostTypeOf(obj), [v])[0]);
	}

	function callMember(obj:Dynamic, name:String, args:Array<Dynamic>):Dynamic {
		if (Std.isOfType(obj, ScriptObject)) {
			var so:ScriptObject = obj;
			var m = so.cls.lookup(name);
			if (m != null)
				return invokeFun(m, obj, args);
			if (so.error != null)
				return mediator.callMethod(so.error, name, args);
		}
		if (obj == null)
			throw "Null Object Reference";
		// The cppia map remap (setString/getInt/...) only applies to map receivers; translating
		// it unconditionally would clobber same-named methods elsewhere (e.g. Bytes.getString).
		if (Std.isOfType(obj, haxe.Constraints.IMap))
			name = hxia.HostCore.mapMethodShim(name);
		return mediator.callMethod(obj, name, hostArgs(hostTypeOf(obj), args));
	}

	// Reflect.field/getProperty over a script class's static member. getProperty honours a property
	// getter (get_<name>); both fall back to the static var/method. Routes through the interpreter's
	// own static tables rather than host Reflect on the ScriptClass descriptor (which has no fields).
	function staticGet(cls:ScriptClass, name:String, useProperty:Bool):Dynamic {
		if (useProperty) {
			var getter = scriptStatics.get(cls.name + ".get_" + name);
			if (getter != null)
				return invokeFun(getter, null, []);
		}
		return getStatic(cls.name + "." + name, cls.name, name);
	}

	function staticSet(cls:ScriptClass, name:String, v:Dynamic, useProperty:Bool):Void {
		if (useProperty) {
			var setter = scriptStatics.get(cls.name + ".set_" + name);
			if (setter != null) {
				invokeFun(setter, null, [v]);
				return;
			}
		}
		setStatic(cls.name + "." + name, cls.name, name, v);
	}

	// Read a static field: a script static var if we own it, else a host static (Reflect on
	// the resolved class). Statics the interpreter does not know resolve through the mediator's
	// class, keeping host access on the single mediated seam.
	function getStatic(key:String, type:String, name:String):Dynamic {
		if (scriptStaticVars.exists(key))
			return scriptStaticVars.get(key);
		// A static method of a script class read as a value: return a bound-free closure, cached so a
		// repeated read yields the same closure (Reflect.compareMethods(C.m, C.m) must hold).
		var fun = scriptStatics.get(type + "." + name);
		if (fun != null) {
			if (scriptStaticClosures.exists(key))
				return scriptStaticClosures.get(key);
			var closure = Reflect.makeVarArgs(function(args:Array<Dynamic>) return invokeFun(fun, null, args));
			scriptStaticClosures.set(key, closure);
			return closure;
		}
		// Math constants are inline/property statics on js, so reflection reads null; return the
		// literal values.
		if (type == "Math") {
			switch (name) {
				case "NaN": return Math.NaN;
				case "POSITIVE_INFINITY": return Math.POSITIVE_INFINITY;
				case "NEGATIVE_INFINITY": return Math.NEGATIVE_INFINITY;
				case "PI": return Math.PI;
				case _:
			}
		}
		var cls = resolveClass(type);
		return mediator.getField(cls, name);
	}

	function setStatic(key:String, type:String, name:String, v:Dynamic):Void {
		// A static of a script class writes to our own store, never the host: the class exists only
		// in the cppia. This also covers reassigning a `dynamic static function` (stored in
		// scriptStatics as a body); the new value lands in scriptStaticVars, which getStatic reads
		// first, so the override wins over the original body.
		if (scriptStaticVars.exists(key) || scriptClasses.exists(type))
			scriptStaticVars.set(key, v);
		else
			mediator.setField(resolveClass(type), name, v);
	}

	function enumIdxOf(enumTypeId:Int, ctorNameId:Int):Int {
		var key = types[enumTypeId] + "." + strings[ctorNameId];
		var i = enumCtorIndex.get(key);
		if (i == null)
			throw new InterpError("hxia: unknown enum constructor " + key);
		return i;
	}

	final classCache:Map<String, Class<Dynamic>> = new Map();

	// A CLASSOF operand is a cpp-style path ("::String", "::haxe::Exception"); resolve to a
	// runtime Class for isOfType/casts.
	final enumCache:Map<String, Enum<Dynamic>> = new Map();

	// Try to resolve a host enum type (cpp-pathed) to a runtime Enum; null if the host has no
	// such enum (i.e. it is a script-defined enum). A std enum (e.g. ValueType) is embedded in
	// the cppia as a decl but MUST behave as a host enum so its values interop with host
	// functions (Type.typeof), so host resolution takes precedence over the script index.
	function tryResolveEnumHost(name:String):Null<Enum<Dynamic>> {
		if (enumCache.exists(name))
			return enumCache.get(name);
		var dotted = StringTools.replace(StringTools.startsWith(name, "::") ? name.substr(2) : name, "::", ".");
		var re = Type.resolveEnum(dotted);
		enumCache.set(name, re);
		return re;
	}

	function resolveClass(name:String):Class<Dynamic> {
		var c = classCache.get(name);
		if (c != null)
			return c;
		var rc = tryResolveClass(name);
		if (rc == null)
			throw new InterpError("hxia: cannot resolve class '" + stripPath(name) + "'");
		return rc;
	}

	static inline function stripPath(name:String):String
		return StringTools.replace(StringTools.startsWith(name, "::") ? name.substr(2) : name, "::", ".");

	function tryResolveClass(name:String):Null<Class<Dynamic>> {
		if (classCache.exists(name))
			return classCache.get(name);
		var rc = Type.resolveClass(stripPath(name));
		classCache.set(name, rc);
		return rc;
	}

	// The cppia map remap turns set/get on typed maps into setInt/getString etc.; the neutral
	// host map has set/get, so translate back.

	static function emptyFieldDefault(type:String):Dynamic {
		if (type == null) return null;
		var n = type; var i = n.lastIndexOf(":"); if (i >= 0) n = n.substr(i + 1);
		return switch (n) {
			case "Int" | "UInt" | "Int64" | "Int32" | "int" | "int64" | "unsigned int": 0;
			case "Float" | "Single" | "float" | "double": 0.0;
			case "Bool" | "bool": false;
			case _: null;
		};
	}

	// `a op b` over the kinds the two sides are known to have
	static function binop(op:String, an:OpNode, bn:OpNode):(Dynamic, Dynamic)->Dynamic {
		var ak = an.kind, bk = bn.kind;
		var ints = ak == KInt && bk == KInt;
		return switch (op) {
			case "==", "!=":
				var not = op == "!=";
				if (an.op != "NULL" && bn.op != "NULL" && ak == KStr && bk == KObj) function(a, b) return Values.same(b, a) != not;
				else if (an.op != "NULL" && bn.op != "NULL" && ak == KObj && bk == KStr) function(a, b) return Values.same(a, b) != not;
				else function(a, b) return Values.equal(a, b) != not;
			case "<", ">", "<=", ">=": function(a, b) return Values.order(op, a, b);
			case "+" if (ak == KStr || bk == KStr): function(a, b) return Values.text(a) + Values.text(b);
			case "+" if (!ak.isNumber || !bk.isNumber): Values.add;
			case "+" if (ints): function(a, b) return Values.ints("+", a, b);
			case "-" if (ints): function(a, b) return Values.ints("-", a, b);
			case "*" if (ints): function(a, b) return Values.ints("*", a, b);
			case "%" if (ints): function(a, b) return Values.ints("%", a, b);
			case "+", "-", "*", "/", "%": function(a, b) return Values.floats(op, Values.float(a), Values.float(b));
			case _: function(a, b) return Values.ints(op, Values.int(a), Values.int(b));
		};
	}
}

class ReturnSignal extends haxe.Exception {
	public var value:Dynamic;
	public function new(value:Dynamic) { super("return"); this.value = value; }
}

// Loop control signals. A shared instance avoids allocating on every break/continue (they carry no
// payload); catching by type still works.
class BreakSignal extends haxe.Exception {
	public static final INSTANCE = new BreakSignal();
	public function new() super("break");
}

class ContinueSignal extends haxe.Exception {
	public static final INSTANCE = new ContinueSignal();
	public function new() super("continue");
}

// A value thrown by script `throw`; caught by script `try`. Distinct from ReturnSignal and
// BudgetError so those flow past a catch. A ValueException, so the host catches the value itself.
class ScriptThrow extends haxe.ValueException {
	public function new(value:Dynamic) super(value);
}

// A script class descriptor: its constructor and instance-method FUN nodes, keyed by name,
// plus a link to its super class so dispatch and `super` calls can walk the chain.
class ScriptClass {
	public var name:String;
	public var superName:Null<String>;
	public var superClass:Null<ScriptClass>;
	public var ctor:Null<OpNode>;
	public var methods:Map<String, OpNode> = new Map();
	public var instanceVars:Array<String> = [];
	public var instanceVarTypes:Map<String, String> = new Map();
	public var staticFields:Array<String> = [];
	// Directly-declared interface names (raw cppia type strings); the transitive implements-check
	// lives in Interp.scriptClassImplements, which resolves interface names to their descriptors.
	public var interfaces:Array<String> = [];
	public var isInterface:Bool = false;
	public final world:Interp;

	public function new(name:String, world:Interp) {
		this.name = name;
		this.world = world;
	}

	public function toString():String
		return name;

	// Resolve a method by name, walking up the super chain (virtual dispatch).
	public function lookup(name:String):Null<OpNode> {
		var c = this;
		while (c != null) {
			var m = c.methods.get(name);
			if (m != null)
				return m;
			c = c.superClass;
		}
		return null;
	}

	// Instance fields (vars + methods) for Type.getInstanceFields, in declaration order and
	// walking up the super chain (super first, matching Haxe), deduplicated.
	public function instanceFields():Array<String> {
		var out:Array<String> = [];
		var chain:Array<ScriptClass> = [];
		var c = this;
		while (c != null) { chain.unshift(c); c = c.superClass; }
		for (k in chain) {
			for (v in k.instanceVars)
				if (out.indexOf(v) < 0) out.push(v);
			for (m in k.methods.keys())
				if (out.indexOf(m) < 0) out.push(m);
		}
		return out;
	}
}

// A script enum descriptor: its constructors by name and index, for Type.resolveEnum /
// createEnum / getEnumConstructs and enum reflection.
class ScriptEnum {
	public var name:String;
	public var ctorNames:Array<String> = [];
	public var ctorArity:Array<Int> = [];
	// The enum's compiler-generated __meta__ expression (haxe.rtti.Meta reads it); evaluated lazily.
	public var metaExpr:Null<hxia.cppia.OpTree.OpNode> = null;
	public var meta:Dynamic = null;
	public function new(name:String) this.name = name;

	public function indexOf(ctor:String):Int
		return ctorNames.indexOf(ctor);

	public function toString():String
		return name;
}

// A script-class instance: its class descriptor plus a field map. Fields and methods on it
// are resolved by the interpreter (getMember/setMember/callMember), never by raw host
// reflection, so a script object stays inside the same mediated model as host values.
class ScriptObject {
	public var cls:ScriptClass;
	public var fields:Map<String, Dynamic> = new Map();
	// Bound method closures cached per name, so `o.m` reads the same closure each time - matching
	// Haxe's stable bound methods and letting Reflect.compareMethods(o.m, o.m) hold.
	public var bound:Map<String, Dynamic> = new Map();
	// The exception behind an instance of a class that extends haxe.Exception
	public var error:Null<haxe.Exception> = null;

	public function new(cls:ScriptClass) this.cls = cls;

	// The host prints a script value by calling this
	public function toString():String
		return cls.world.print(this);
}

// A CLASSOF token for a primitive type, which has no runtime Class on some targets (js). It
// dispatches isOfType with literal type checks that compile correctly on every host.
class PrimType {
	public var name:String;
	public function new(name:String) this.name = name;

	// Interned per name so a primitive type token compares equal to itself (`Int == Int`), matching
	// Haxe where a Class value is a singleton; a fresh instance per CLASSOF would break reflection.
	static var cache:Map<String, PrimType> = new Map();

	public static function of(name:String):PrimType {
		var t = cache.get(name);
		if (t == null) {
			t = new PrimType(name);
			cache.set(name, t);
		}
		return t;
	}

	public static function isPrimitive(name:String):Bool {
		return switch (name) {
			case "Int" | "Float" | "Bool" | "UInt" | "Single" | "Dynamic": true;
			// The Class/Enum meta-types have no useful runtime Class; resolve them to a name token on
			// every target (on cpp they otherwise resolve to an aliased host class mis-tagged "Enum").
			case "Class" | "Enum": true;
			case _: false;
		}
	}

	public function toString():String
		return name;

	public function matches(v:Dynamic):Bool {
		return switch (name) {
			case "Int" | "UInt": Std.isOfType(v, Int);
			case "Float" | "Single": Std.isOfType(v, Float);
			case "Bool": Std.isOfType(v, Bool);
			case "Dynamic": true;
			// A class/enum descriptor used as a value is an instance of Class / Enum.
			case "Class": Std.isOfType(v, ScriptClass);
			case "Enum": Std.isOfType(v, ScriptEnum);
			// A host class name whose runtime Class could not be resolved on this target: match by
			// class name up the value's super chain (the same class can present distinct Class
			// objects across the neutral-static boundary, so an identity check is unreliable).
			case _: nameInChain(v, name);
		}
	}

	public static function nameInChain(v:Dynamic, name:String):Bool {
		if (v == null)
			return false;
		// An unqualified name (e.g. the typedef `List`) matches a fully-qualified class whose last
		// path component is the same (`haxe.ds.List`), since resolveClass cannot see the typedef.
		var unqualified = name.indexOf(".") < 0;
		var c = Type.getClass(v);
		while (c != null) {
			var cn = Type.getClassName(c);
			if (cn == name || (unqualified && cn != null && StringTools.endsWith(cn, "." + name)))
				return true;
			c = Type.getSuperClass(c);
		}
		return false;
	}
}

// A script enum value: constructor index (switch dispatches on it), name, and parameters.
class EnumValue {
	public var index:Int;
	public var name:String;
	public var params:Array<Dynamic>;
	public var enumType:String;
	// Set when this wraps a value of a host enum (e.g. haxe.ds.Option). hxcpp miscompiles reading the
	// runtime index/params off a host-enum Dynamic that reaches a switch through the interpreter (a
	// use-after-free-shaped crash), so the interpreter represents host-enum values with this wrapper
	// too and materializes a real host value only at the host boundary (toHostEnum).
	public var hostEnum:Enum<Dynamic>;
	public function new(index:Int, name:String, params:Array<Dynamic>, ?enumType:String, ?hostEnum:Enum<Dynamic>) {
		this.index = index; this.name = name; this.params = params;
		this.enumType = enumType;
		this.hostEnum = hostEnum;
	}

	// Haxe enum string form: `Name` for a no-arg constructor, `Name(p0,p1)` otherwise. Host
	// Std.string calls this automatically, so script enums stringify like real ones everywhere.
	public function toString():String {
		if (params == null || params.length == 0)
			return name;
		var s = name + "(";
		for (i in 0...params.length) {
			if (i > 0)
				s += ",";
			s += Values.text(params[i]);
		}
		return s + ")";
	}
}
