// Runs one .cppia on hxia's tiers and compares each case with libhxcpp's answer (expected.txt).
//   node build/tiers.js <file.cppia> <expected.txt> [tier,tier] [main class]
// Built for another target it has the interpreter alone: build/cpp/Tiers <file.cppia> <expected.txt>
class Tiers
{
	// Where hxia answers otherwise than libhxcpp's cppia, and means to
	static final OTHERWISE:Map<String, String> = [
		// libhxcpp's cppia cannot take a host enum's constructor as a function
		"shapeMake" => "6 Box(1,2)",
		// It answers "" for the character of a null String, where a compiled program throws
		"nullUse" => [for (i in 0...8) "threw Null Object Reference"].join(";"),
		// It keeps the fields of an object in an order of its own, which js does not have
		#if js "anonText" => "[a => 1][b => x, c => [1,2], d => [e => null]]function" #end
	];

	// The sandboxed tiers let null through a checked cast, as Haxe does and hxcpp's own cppia does not
	static final SANDBOXED:Map<String, String> = [
		"castOwn" => "threw Invalid Cast;null;counter;threw Invalid Cast;counter",
		"castUsed" => "null;threw Invalid Cast;b"
		// The objects of these tiers are js's own, which lists whole numbers first
		#if js , "fieldOrder" => "1,2,10,b,a,c,01 1,2,10,b,a,c,01 1,2,10,b,a,c,01 1,3,z,y" #end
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
		#if js
		if (tier == "direct") b.direct();
		#end
		b.logSink((level, text, pos) -> if (level != Info) say("  " + text));
		if (tier == "T1") b.pin(haxe.crypto.Sha256.make(bytes).toHex());
		return b.build();
	}

	// A module of a host that exposes one class and not the std reaches for a class it was not given
	static function sneak(tier:String, path:String, name:String):String
	{
		var bytes = read(StringTools.replace(path, haxe.io.Path.withoutDirectory(path), "sneak.cppia"));
		var b = hxia.Host.build().expose(HostUtil);
		if (tier == "T1") b.pin(haxe.crypto.Sha256.make(bytes).toHex());
		return try
		{
			var mod = new hxia.Runtime(b.build()).load(bytes);
			mod.boot();
			"" + mod.invoke("Sneak." + name);
		}
		catch (e:haxe.Exception) e.message;
	}

	static function read(path:String):haxe.io.Bytes
	{
		#if js
		var data:js.lib.Uint8Array = js.Syntax.code("require('fs').readFileSync({0})", path);
		return haxe.io.Bytes.ofData(data.buffer.slice(data.byteOffset, data.byteOffset + data.byteLength));
		#else
		return sys.io.File.getBytes(path);
		#end
	}

	static function main():Void
	{
		#if js
		var args:Array<String> = js.Syntax.code("process.argv.slice(2)");
		#else
		var args = Sys.args();
		#end
		var bytes = read(args[0]);
		var text = read(args[1]).toString();
		var lines = StringTools.replace(text, "\r", "").split("\n").filter(l -> l != "");
		var tiers = args[2] != null ? args[2].split(",") : #if js ["direct", "T1", "T3"] #else ["T3"] #end;
		var main = args[3] != null ? args[3] : "Gaps", bad = 0;
		if (lines.length == 0)
		{
			say("no answers in " + args[1]);
			bad++;
		}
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
			var skipped = 0;
			for (l in lines)
			{
				var at = l.indexOf("\t");
				#if !js
				// A C++ host reads an interface's methods off the object it is given, and a script
				// instance is no such object: the program ends there
				if (INTERPRETED.exists(l.substr(0, at)) || l.substr(0, at) == "toolIs")
				{
					skipped++;
					continue;
				}
				#end
				var name = l.substr(0, at), want = expected(tier, name, l.substr(at + 1));
				var got = try "" + mod.invoke(main + "." + name) catch (e:haxe.Exception) "error: " + e.message;
				if (tier != "direct")
				{
					// hxia names the type a cast was to; hxcpp does not
					got = ~/Cannot cast to [A-Za-z]+/g.replace(got, "Invalid Cast");
					if (EXTENDS.contains(name) && REFUSED.match(got)) got = want;
				}
				if (got != want) failed.push('  $name: got "$got", want "$want"');
			}
			// Only the sandboxed tiers have a policy to ask
			if (tier != "direct")
				for (name in ["read", "write", "call"])
				{
					var got = sneak(tier, args[0], name);
					if (got != 'hxia: reflective access to HostHidden.${name == "call" ? "tell" : "word"} denied by policy')
						failed.push('  sneak $name: $got');
				}
			var checked = lines.length - skipped + (tier == "direct" ? 0 : 3);
			say('$tier: ${checked - failed.length} of $checked pass' + (skipped > 0 ? ', $skipped left out: a script instance given to a C++ host as an interface' : ""));
			for (f in failed) say(f);
			bad += failed.length;
		}
		#if js
		if (main == "Gaps")
			bad += Steps.run(say, bytes, read(haxe.io.Path.directory(args[0]) + "/asks.cppia"));
		js.Syntax.code("process.exitCode = {0}", bad == 0 ? 0 : 1);
		#else
		Sys.exit(bad == 0 ? 0 : 1);
		#end
	}

	static function say(s:String):Void
		#if js js.Syntax.code("console.log({0})", s) #else Sys.println(s) #end;
}
