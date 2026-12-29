package hxc.generators.cpp;

import hxc.ast.Ast;
import hxc.core.Type;
import hxc.core.TexprTools;
import hxc.core.TypeFunctions;
import hxc.generators.cpp.CppType;

// hxc.generators.cpp.CppiaClosures: which calls through a function value give a result of a type that is
// known. The declared type does not say it: a function that returns a Null<Int>, a map's `get` say, is a
// function that returns an Int to the typer, and its null has to stay one. A function literal converts what
// it returns to its own type, so the type is known where every function the call can reach is a literal:
// one called where it stands, or a local that only ever holds literals.
class CppiaClosures {
	// The result type of the literals a local holds, by the local's id; null once it can hold anything else.
	final results:Map<Int, Null<T>> = new Map();

	// `args` are the arguments of the function whose body `root` is.
	public function new(root:TExpr, args:Array<TVar>) {
		for (v in args) writeType(v, null);
		scan(root);
	}

	static function strip(e:TExpr):TExpr {
		return switch (e.expr) {
			case TParenthesis(e1) | TMeta(_, e1) | TCast(e1, null): strip(e1);
			case _: e;
		}
	}

	// A local that a closure captures and something writes is an array of one element by now.
	static function isArray(v:TVar):Bool {
		return switch (TypeFunctions.follow(v.type)) {
			case TInst({path: {pack: [], name: "Array"}}, _): true;
			case _: false;
		}
	}

	// The local that `e` reads or writes the function of.
	static function localOf(e:TExpr):Null<TVar> {
		return switch (strip(e).expr) {
			case TLocal(v) if (!isArray(v)): v;
			case TArray({expr: TLocal(v)}, {expr: TConst(TInt(i))}) if (i == 0 && isArray(v)): v;
			case _: null;
		}
	}

	function write(v:TVar, value:Null<TExpr>):Void {
		if (value == null) return;
		switch (strip(value).expr) {
			// A local without a function yet can not be called.
			case TConst(TNull):
			case TArrayDecl([one]) if (isArray(v)): write(v, one);
			case TFunction(tf): writeType(v, tf.type);
			case _: writeType(v, null);
		}
	}

	function writeType(v:TVar, t:Null<T>):Void {
		if (results.exists(v.id)) {
			var known = results.get(v.id);
			if (known == null || t == null || name(known) != name(t)) t = null;
		}
		results.set(v.id, t);
	}

	static inline function name(t:T):String return CppiaWriter.callTypeName(CppTypeOf.cppTypeOf(t));

	function scan(e:TExpr):Void {
		switch (e.expr) {
			case TVarExpr(v, init):
				write(v, init);
			case TBinop(OpAssign, target, value) if (localOf(target) != null):
				write(localOf(target), value);
				scan(value);
				return;
			case TBinop(OpAssignOp(_), target, _) | TUnop(Increment | Decrement, _, target) if (localOf(target) != null):
				writeType(localOf(target), null);
			case TFunction(tf):
				for (a in tf.args) writeType(a.v, null);
			case TFor(v, _, _):
				writeType(v, null);
			case TTry(_, catches):
				for (c in catches) writeType(c.v, null);
			// The element of a local's array, read.
			case TArray(_, _) if (localOf(e) != null):
				return;
			// The array itself, which can be written where it goes.
			case TLocal(v) if (isArray(v)):
				writeType(v, null);
			case _:
		}
		TexprTools.iter(scan, e);
	}

	// The type to note for the call `e`, or null when its result has to stay a Dynamic.
	public function callType(e:TExpr):Null<CppType> {
		var call = strip(e);
		return switch (call.expr) {
			case TCall(callee, _):
				var t = CppTypeOf.cppTypeOf(call.type);
				var result = switch (strip(callee).expr) {
					case TFunction(tf): tf.type;
					case _:
						var v = localOf(callee);
						v == null ? null : results.get(v.id);
				}
				// Nothing reads the result of a call that has none.
				t.match(TCppVoid) || (result != null && name(result) == name(call.type)) ? t : null;
			case _: null;
		}
	}
}
