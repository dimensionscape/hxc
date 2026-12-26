// Runs one .cppia on hxia's tiers and compares each case with libhxcpp's answer (expected.txt).
//   node build/tiers.js <file.cppia> <expected.txt> [tier,tier]
class Tiers
{
	static var fs:Dynamic = js.Syntax.code("require('fs')");

	static function host(tier:String, bytes:haxe.io.Bytes):hxia.Host
	{
		var b = hxia.Host.build().exposeStd().expose(HostBase).expose(HostUtil).expose(cast HostTool)
			.expose(cast haxe.Exception).expose(haxe.io.BytesBuffer);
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
				var name = l.substr(0, at), want = l.substr(at + 1);
				var got = try "" + mod.invoke("Gaps." + name) catch (e:haxe.Exception) "error: " + e.message;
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
