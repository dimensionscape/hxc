import haxe.macro.Context;
import haxe.macro.Expr;

class Tool {
	/** A block that declares a local, so each call of it takes ids in the macro and in the program. **/
	public static macro function twice(e:Expr):Expr
		return macro {
			var once = $e;
			once + once;
		};

	#if macro
	/** Ends the compilation once everything is typed, and as a success. **/
	static function leaveAfterTyping()
		Context.onAfterTyping(_ -> Sys.exit(0));
	#end
}
