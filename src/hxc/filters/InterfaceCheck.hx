package hxc.filters;

import hxc.ast.Position;
import hxc.ast.Ast;
import hxc.core.Type;
import hxc.core.TypeFunctions;
import hxc.core.TypeUnification;
import hxc.core.TypeUnification.UnifyError;
import hxc.core.NotFound;
import hxc.context.Context;
import hxc.context.PurityState;
import hxc.context.PurityState.Purity;

// A class that implements an interface must provide each interface field with a compatible signature; a
// missing field or an incompatible redefinition is an error.
class InterfaceCheck {
	// Queued at PConnectField when the heritage is set (TypeResolve.checkHerit). A class whose build macros
	// are still running cannot be checked yet, so the check is queued again once they finish (the
	// BuildMacro pending list).
	public static function checkInterfacesOrDelay(ctx:Context, c:TClass):Void {
		var pending = hxc.eval.EvalMacro.buildMacroPending(c);
		if (pending != null) pending.push(() -> ctx.delay(Context.PConnectField, () -> checkInterfacesOrDelay(ctx, c)));
		else checkInterfaces(ctx, c);
	}

	public static function checkInterfaces(ctx:Context, c:TClass):Void {
		// The Proxy package and extern C#-native classes are exempt.
		if (c.path.pack.length > 0 && c.path.pack[0] == "Proxy") return;
		if (TypeFunctions.hasClassFlag(c, CExtern) && TypeFunctions.hasMeta(":cs.native", c.meta)) return;
		for (imp in c.interfaces) checkInterface(ctx, c, imp.c, imp.params);
	}

	// Find a field on the class or a superclass, not on an interface, returning its param-mapping
	// function, mapped type, and field. The super's field type goes through applyParams, which forces
	// a lazy one - its body types there.
	static function classFieldNoInterf(c:TClass, name:String):{map:T->T, t:T, f:TClassField} {
		var own = c.fields.get(name);
		if (own != null) return {map: function(t) return t, t: own.type, f: own};
		if (c.superClass == null) throw new NotFound("InterfaceCheck.hx:38");
		var sup = c.superClass;
		var r = TypeFunctions.rawClassField(function(f) return f.type, sup.c, sup.params, name);
		var map = function(t) return TypeFunctions.applyParams(sup.c.params, sup.params, t);
		return {map: map, t: TypeFunctions.applyParams(sup.c.params, sup.params, r.t), f: r.f};
	}

	// The super-interfaces first, then the interface's fields in ascending name order, each with its
	// overloads in reverse
	static function checkInterface(ctx:Context, c:TClass, intf:TClass, params:TParams):Void {
		for (i2 in intf.interfaces)
			checkInterface(ctx, c, i2.c, [for (p in i2.params) TypeFunctions.applyParams(intf.params, params, p)]);
		var p = c.namePos;
		var names = [for (k in intf.fields.keys()) k];
		hxc.core.StringSort.sort(names);
		for (name in names) {
			var cf = intf.fields.get(name);
			checkField(ctx, c, intf, params, cf, p);
			if (TypeFunctions.hasClassFieldFlag(cf, CfOverload)) {
				var ol = cf.overloads.copy();
				ol.reverse();
				for (o in ol) checkField(ctx, c, intf, params, o, p);
			}
		}
	}

	static function isMethod(f:TClassField):Bool {
		return switch (f.kind) { case Method(_): true; case _: false; };
	}

	// The interface's field, its type mapped, on the class.
	static function makeImplicitField(ctx:Context, c:TClass, t:T, f:TClassField):TClassField {
		var cf = TypeFunctions.copyField(f);
		cf.overloads = [];
		cf.type = t;
		var existing = c.fields.get(cf.name);
		if (existing != null) {
			hxc.typing.Overloads.forgetOverloads(ctx, c, f.name);
			existing.overloads = [cf].concat(existing.overloads);
		} else {
			// The new field goes first.
			c.fields.set(cf.name, cf);
			c.orderedFields = [cf].concat(c.orderedFields);
		}
		return cf;
	}

	static function checkField(ctx:Context, c:TClass, intf:TClass, params:TParams, f:TClassField, p:Position):Void {
		var t = TypeFunctions.applyParams(intf.params, params, f.type);
		var found:Null<{map:T->T, t:T, f:TClassField}> = null;
		var isOverload = false;
		try {
			found = classFieldNoInterf(c, f.name);
			// An overloaded implementation is the overload of the same signature among every one the class
			// sees (Overloads.getOverloads).
			if (found.f.overloads.length > 0 || TypeFunctions.hasClassFieldFlag(found.f, CfOverload)) {
				var overloads = hxc.typing.Overloads.getOverloads(ctx, c, f.name);
				isOverload = true;
				var match:Null<{t:T, cf:TClassField}> = null;
				for (o in overloads) if (hxc.typing.Overloads.sameOverloadArgs(t, o.t, f, o.cf)) { match = o; break; }
				if (match == null) throw new NotFound("no matching overload");
				found = {map: found.map, t: match.t, f: match.cf};
			}
		} catch (_:NotFound) found = null;
		if (found == null) {
			// A missing field: an abstract class may leave an interface method implicit; a default method
			// becomes an implicit override; otherwise a non-interface class errors.
			if (TypeFunctions.hasClassFlag(c, CAbstract) && isMethod(f)) {
				var cf = makeImplicitField(ctx, c, t, f);
				TypeFunctions.addClassFieldFlag(cf, CfAbstract);
				return;
			}
			if (TypeFunctions.hasClassFieldFlag(f, CfDefault)) {
				var cf = makeImplicitField(ctx, c, t, f);
				cf.expr = null;
				TypeFunctions.addClassFieldFlag(cf, CfExtern);
				TypeFunctions.addClassFieldFlag(cf, CfOverride);
				return;
			}
			if (!TypeFunctions.hasClassFlag(c, CInterface)) {
				// A missing overload names the signature it needed.
				var msg = if (isOverload) {
					var pctx = hxc.core.TPrinting.printContext();
					var args = switch (TypeFunctions.follow(f.type)) {
						case TFun(sig): [for (a in sig.args) (a.opt ? "?" : "") + a.name + " : " + hxc.core.TPrinting.sType(pctx, a.t)].join(", ");
						case _: throw "overload is not a function";
					};
					"No suitable overload for " + f.name + "( " + args + " ), as needed by " + Context.sTypePath(intf.path) + " was found";
				} else {
					"Field " + f.name + " needed by " + Context.sTypePath(intf.path) + " is missing";
				};
				ctx.addDiagnostic(msg, p);
			}
			return;
		}
		// Delayed to PForce: the found field's type is forced, then compared
		var f2 = found.f;
		ctx.delay(Context.PForce, function() {
			TypeFunctions.follow(f2.type);
			checkFoundField(ctx, c, intf, params, f, found);
		});
	}

	// The compatibility half of the field check (the PForce body).
	static function checkFoundField(ctx:Context, c:TClass, intf:TClass, params:TParams, f:TClassField, found:{map:T->T, t:T, f:TClassField}):Void {
		var f2 = found.f;
		var t2 = found.t;
		var fp = f2.namePos;
		function mkind(m:MethodKind):Int return switch (m) { case MethNormal | MethInline: 0; case MethDynamic: 1; case MethMacro: 2; };
		if (TypeFunctions.hasClassFieldFlag(f, CfPublic) && !TypeFunctions.hasClassFieldFlag(f2, CfPublic) && !TypeFunctions.hasMeta(":compilerGenerated", f.meta)) {
			ctx.addDiagnostic("Field " + f.name + " should be public as requested by " + Context.sTypePath(intf.path), fp);
			return;
		}
		var kindOk = TypeUnification.unifyKind(f2.kind, f.kind) && switch [f.kind, f2.kind] {
			case [Var(_), Var(_)]: true;
			case [Method(m1), Method(m2)]: mkind(m1) == mkind(m2);
			case _: false;
		};
		if (!kindOk) {
			ctx.addDiagnostic("Field " + f.name + " has different property access than in " + Context.sTypePath(intf.path)
				+ " (" + hxc.core.TPrinting.sKind(f2.kind) + " should be " + hxc.core.TPrinting.sKind(f.kind) + ")", fp);
			return;
		}
		var map1 = function(tt:T) return TypeFunctions.applyParams(intf.params, params, tt);
		try {
			validRedefinition(map1, found.map, f2, t2, f, TypeFunctions.applyParams(intf.params, params, f.type));
		} catch (e:UnifyError) {
			if (!(TypeFunctions.hasMeta(":cs.native", c.meta) && TypeFunctions.hasClassFlag(c, CExtern))) {
				// The depth-1 messages carry the "... " prefix; the classic formatter keeps it and prefixes
				// continuation lines, the indent formatter strips it.
				ctx.addDiagnostic("Field " + f.name + " has different type than in " + Context.sTypePath(intf.path), fp);
				ctx.addDiagnostic("... Interface field is defined here", f.pos, 1);
				ctx.addDiagnostic("... " + hxc.core.TPrinting.betterErrorMessage(e.errors), fp, 1);
			}
		}
	}

	// Child = f1/t1, parent = f2/t2.
	public static function validRedefinition(map1:T->T, map2:T->T, f1:TClassField, t1:T, f2:TClassField, t2:T):Void {
		function valid(a:T, b:T):Void {
			TypeUnification.unifyDefault(a, b);
			if (TypeFunctions.isNull(a) != TypeFunctions.isNull(b)
				|| (isDynamicT(TypeFunctions.follow(a)) && !isDynamicT(TypeFunctions.follow(b))))
				throw new UnifyError([Cannot_unify(a, b)], "InterfaceCheck.hx:114");
		}
		// A field that OVERRIDES a pure one, and carries no purity metadata of its own, is marked
		// `@:pure(expect, <the parent's position>)` here. That is what turns the override's purity node
		// into ExpectPure, so taint raises a purity conflict on it instead of quietly marking it Impure -
		// the whole `Impure field overrides a @:pure one` report hangs off this one line. Reading the
		// child's own metadata alone can never see it.
		switch [PurityState.getPurityFromMeta(f2.meta), PurityState.getPurityFromMeta(f1.meta)] {
			case [Pure, MaybePure]:
				f1.meta = [{
					name: ":pure",
					params: [new hxc.ast.Ast.Expr(EConst(CIdent("expect")), f2.pos)],
					pos: Position.nullPos
				}].concat(f1.meta);
			case [ExpectPure(p), MaybePure]:
				f1.meta = [{
					name: ":pure",
					params: [new hxc.ast.Ast.Expr(EConst(CIdent("expect")), p)],
					pos: Position.nullPos
				}].concat(f1.meta);
			case _:
		}
		// Type parameters: for equal non-empty param lists both types are applied to the same fresh
		// placeholder types; any other param list leaves the types unchanged.
		var pt1 = t1, pt2 = t2;
		if (f1.params.length == f2.params.length && f1.params.length > 0) {
			var monos:TParams = [for (tp in f1.params) TInst(TypeFunctions.mkClass(TypeFunctions.nullModule, {pack: [], name: tp.name}, Position.nullPos, Position.nullPos), [])];
			pt1 = TypeFunctions.applyParams(f1.params, monos, t1);
			pt2 = TypeFunctions.applyParams(f2.params, monos, t2);
		}
		switch [f1.kind, f2.kind] {
			case [Method(m1), Method(m2)] if (m1 != MethDynamic && m2 != MethDynamic):
				switch [TypeFunctions.follow(pt1), TypeFunctions.follow(pt2)] {
					case [TFun(sig1), TFun(sig2)]:
						if (sig1.args.length != sig2.args.length) throw new UnifyError([Unify_custom("Different number of function arguments")], "InterfaceCheck.hx:129");
						// `i` is 0 while checking the return, then the 1-based argument index. The failing
						// position selects Invalid_return_type vs Invalid_function_argument.
						var i = 0;
						try {
							valid(sig1.ret, sig2.ret);
							for (k in 0...sig1.args.length) {
								i = k + 1;
								var a1 = sig1.args[k], a2 = sig2.args[k];
								if (a1.opt != a2.opt) throw new UnifyError([Not_matching_optional(a1.name)], "InterfaceCheck.hx:138");
								try valid(a2.t, a1.t) catch (_:UnifyError) throw new UnifyError([Cannot_unify(a1.t, a2.t)], "InterfaceCheck.hx:139");
							}
						} catch (e:UnifyError) {
							var msg:UnifyErrorKind = i == 0 ? Invalid_return_type : Invalid_function_argument(i, sig1.args.length);
							throw new UnifyError([Cannot_unify(pt1, pt2), msg].concat(e.errors), "InterfaceCheck.hx:143");
						}
					case _:
				}
			case [_, Var(vk)] if (vk.write.match(AccNo) || vk.write.match(AccNever)):
				valid(pt1, pt2); // Write variance
			case [_, Var(vk)] if (vk.read.match(AccNo) || vk.read.match(AccNever)):
				valid(pt2, pt1); // Read variance
			case _ if (TypeFunctions.hasClassFieldFlag(f2, CfFinal)):
				valid(pt1, pt2);
			case _:
				TypeUnification.typeEqKind(EqStrict, pt1, pt2);
				if (TypeFunctions.isNull(pt1) != TypeFunctions.isNull(pt2)) throw new UnifyError([Cannot_unify(pt1, pt2)], "InterfaceCheck.hx:155");
		}
	}

	static function isDynamicT(t:T):Bool {
		return switch (t) { case TDynamic(_): true; case _: false; };
	}
}
