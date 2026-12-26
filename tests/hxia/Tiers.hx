// Runs one .cppia on hxia's tiers and compares each case with libhxcpp's answer (expected.txt).
//   node build/tiers.js <file.cppia> <expected.txt> [tier,tier]
class Tiers
{
	static var fs:Dynamic = js.Syntax.code("require('fs')");

	// Where hxia answers otherwise than libhxcpp's cppia, and means to
	static final OTHERWISE:Map<String, String> = [
		// libhxcpp's cppia cannot take a host enum's constructor as a function
		"shapeMake" => "6 Box(1,2)",
		// It answers "" for the character of a null String, where a compiled program throws
		"nullUse" => [for (i in 0...8) "threw Null Object Reference"].join(";"),
		// It keeps the fields of an object in an order of its own
		"anonText" => "[a => 1][b => x, c => [1,2], d => [e => null]]function"
	];

	// The sandboxed tiers let null through a checked cast, as Haxe does and hxcpp's own cppia does not
	static final SANDBOXED:Map<String, String> = [
		"castOwn" => "threw Invalid Cast;null;counter;threw Invalid Cast;counter",
		"castUsed" => "null;threw Invalid Cast;b"
	];

	// The sandboxed tiers refuse a class that extends one of the host's, since it would reach that
	// class's private members. These cases have such a class.
	static final EXTENDS:Array<String> = ("kid kidFields kidSuper kidDeep kidIs kidType kidHost kidBack kidReflect kidMake"
		+ " kidDynamic kidMethod tool toolIs castClass castHost").split(" ");
	static final REFUSED = ~/^error: hxia: (Kid|KidTool|Grandkid) extends the host class (HostBase), which a sandboxed module cannot do$/;

	// The interpreter's instances are no objects of the host's, so a host interface does not find its
	// methods on one; an application binds the interface with Bind instead.
	static final INTERPRETED:Map<String, String> = ["toolOnly" => "error: t.use is not a function", "tool" => "error: t.use is not a function"];

	static function expected(tier:String, name:String, want:String):String
		return tier == "T3" && INTERPRETED.exists(name) ? INTERPRETED.get(name)
			: tier != "direct" && SANDBOXED.exists(name) ? SANDBOXED.get(name)
			: OTHERWISE.exists(name) ? OTHERWISE.get(name) : want;

	static function host(tier:String, bytes:haxe.io.Bytes):hxia.Host
	{
		var b = hxia.Host.build().exposeStd().expose(HostBase).expose(HostUtil).expose(cast HostTool)
			.expose(cast haxe.Exception);
		if (tier == "direct") b.direct();
		b.logSink((level, text, pos) -> if (level != Info) say("  " + text));
		if (tier == "T1") b.pin(haxe.crypto.Sha256.make(bytes).toHex());
		return b.build();
	}

	static function main():Void
	{
		var args:Array<String> = js.Syntax.code("process.argv.slice(2)");
		var data:js.lib.Uint8Array = fs.readFileSync(args[0]);
		var bytes = haxe.io.Bytes.ofData(data.buffer.slice(data.byteOffset, data.byteOffset + data.byteLength));
		var lines:Array<String> = StringTools.replace(fs.readFileSync(args[1], "utf8"), "\r", "").split("\n").filter(l -> l != "");
		var tiers = args[2] == null ? ["direct", "T1", "T3"] : args[2].split(",");
		var bad = 0;
		for (tier in tiers)
		{
			var failed = [];
			var mod:hxia.Module = null;
			try
			{
				mod = new hxia.Runtime(host(tier, bytes)).load(bytes);
				if (mod.tier != tier) throw "got tier " + mod.tier;
				mod.boot();
			}
			catch (e:haxe.Exception)
			{
				say('$tier: did not load: ' + e.message + "\n" + e.stack);
				bad++;
				continue;
			}
			for (l in lines)
			{
				var at = l.indexOf("\t");
				var name = l.substr(0, at), want = expected(tier, name, l.substr(at + 1));
				var got = try "" + mod.invoke("Gaps." + name) catch (e:haxe.Exception) "error: " + e.message;
				if (tier != "direct")
				{
					// hxia names the type a cast was to; hxcpp does not
					got = ~/Cannot cast to [A-Za-z]+/g.replace(got, "Invalid Cast");
					if (EXTENDS.contains(name) && REFUSED.match(got)) got = want;
				}
				if (got != want) failed.push('  $name: got "$got", want "$want"');
			}
			say('$tier: ${lines.length - failed.length} of ${lines.length} pass');
			for (f in failed) say(f);
			bad += failed.length;
		}
		js.Syntax.code("process.exitCode = {0}", bad == 0 ? 0 : 1);
	}

	static function say(s:String):Void js.Syntax.code("console.log({0})", s);
}
