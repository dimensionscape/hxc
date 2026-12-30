// The reference: the same .cppia run by libhxcpp's own cppia, a line "name TAB answer" for each case.
//   build/oracle/Oracle <file.cppia> [main class]
class Oracle
{
	static function main():Void
	{
		var module = cpp.cppia.Module.fromData(sys.io.File.getBytes(Sys.args()[0]).getData());
		module.boot();
		var gaps:Dynamic = module.resolveClass(Sys.args().length > 1 ? Sys.args()[1] : "Gaps");
		var names:Array<String> = Reflect.callMethod(null, Reflect.field(gaps, "names"), []);
		for (n in names)
		{
			var text = try Reflect.callMethod(null, Reflect.field(gaps, n), []) catch (e:Dynamic) "error: " + Std.string(e);
			Sys.println(n + "\t" + text);
		}
	}
}
