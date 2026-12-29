import haxe.macro.Context;
import haxe.macro.Expr;

class Builds {
	public static macro function add():Array<Field> {
		var fields = Context.getBuildFields();
		fields.push({name: "x", pos: Context.currentPos(), access: [APublic, AStatic], kind: FVar(macro :NotThere, macro 1)});
		return fields;
	}

	public static macro function mend():Array<Field> {
		var fields = Context.getBuildFields();
		for (f in fields) if (f.name == "x") f.kind = FVar(macro :Int, macro 2);
		return fields;
	}
}
