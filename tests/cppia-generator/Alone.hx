import hxc.ast.Position;
import hxc.context.Context;
import hxc.core.Type;
import hxc.core.TypeFunctions;
import hxc.generators.cpp.CppiaGen;
import hxc.generators.cpp.CppiaWriter;

/**
	A program with the cppia generator and no other part of the compiler, as a translator from another
	language into cppia is: it makes a typed class by hand and has the generator write it.
**/
class Alone {
	static final P = Position.nullPos;

	static function make(e:TExprExpr, t:T):TExpr
		return TypeFunctions.mk(e, t, P);

	static function method(c:TClass, name:String, isStatic:Bool, args:Array<TVar>, ret:T, body:Array<TExpr>):TClassField {
		var type = TFun({args: [for (a in args) {name: a.name, opt: false, t: a.type}], ret: ret});
		var f = TypeFunctions.mkField(name, type, P, P, true, isStatic);
		f.kind = Method(MethNormal);
		f.expr = make(TFunction({args: [for (a in args) {v: a}], type: ret, expr: make(TBlock(body), ret)}), type);
		if (isStatic) {
			c.statics.set(name, f);
			c.orderedStatics.push(f);
		} else {
			c.fields.set(name, f);
			c.orderedFields.push(f);
		}
		return f;
	}

	static function main() {
		var context = new Context();
		for (d in ["cppia", "cpp"])
			context.defines.rawDefine(d);
		var float = context.basic.tfloat, void = context.basic.tvoid;
		var c = TypeFunctions.mkClass(TypeFunctions.nullModule, {pack: ["made"], name: "Point"}, P, P);
		var self = TInst(c, []);
		var x = TypeFunctions.mkField("x", float, P, P, true, false);
		x.kind = Var({read: AccNormal, write: AccNormal});
		c.fields.set("x", x);
		c.orderedFields.push(x);

		var by = TypeFunctions.allocVar(VUser(TVOArgument), "by", float, P);
		var here = make(TField(make(TConst(TThis), self), FInstance(c, [], x)), float);
		var move = method(c, "move", false, [by], float, [
			make(TBinop(OpAssignOp(OpAdd), here, make(TLocal(by), float)), float),
			make(TReturn(here), float)
		]);
		var point = TypeFunctions.allocVar(VUser(TVOArgument), "point", TypeFunctions.tDynamic, P);
		method(c, "twice", true, [point], void, [
			make(TCall(make(TField(make(TCast(make(TLocal(point), point.type), null), self), FInstance(c, [], move)), move.type), [make(TConst(TFloat("2.5")), float)]), float)
		]);

		var writer = new CppiaWriter(context, "", true);
		CppiaGen.generateScriptClass(context, writer, c);
		Sys.print(@:privateAccess writer.buffer.getBytes().toString());
	}
}
