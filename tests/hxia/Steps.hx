#if js
// Loads modules with LoadSteps, a class at a time
class Steps
{
	public static function run(say:String->Void, whole:haxe.io.Bytes):Int
	{
		var bad = 0;
		function check(name:String, got:String, want:String)
			if (got != want)
			{
				say('  steps $name: got "$got", want "$want"');
				bad++;
			}
		var runtime = new hxia.Runtime(hxia.Host.build().direct().build());
		check("a host without direct()", begin(new hxia.Runtime(hxia.Host.build().exposeStd().build()), whole), "hxia.LoadError");

		check("a whole module", begin(runtime, whole) + " " + runtime.modules.length, "loaded 1");
		say(bad == 0 ? "steps: all pass" : 'steps: $bad fail');
		return bad;
	}

	static function all(steps:hxia.LoadSteps):String
		return try { while (steps.next()) {} "loaded"; } catch (e:haxe.Exception) Type.getClassName(Type.getClass(e));

	static function begin(runtime:hxia.Runtime, bytes:haxe.io.Bytes):String
		return try all(new hxia.LoadSteps(runtime, bytes)) catch (e:haxe.Exception) Type.getClassName(Type.getClass(e));
}
#end
