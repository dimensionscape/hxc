import haxe.macro.Context;
import haxe.macro.Printer;
import haxe.macro.Type;

// Prints the generated body of every static marked @:show, an abstract's methods among them.
class Print {
	public static function init() {
		Context.onGenerate(function(types:Array<Type>) {
			for (t in types) {
				var c = switch t {
					case TInst(_.get() => c, _) if (c.module == "P"): c;
					case _: continue;
				}
				for (f in c.statics.get()) {
					if (f.meta.has(":show"))
						Sys.println(c.name + "." + f.name + ": " + new Printer().printExpr(Context.getTypedExpr(f.expr())));
				}
			}
		});
	}
}
