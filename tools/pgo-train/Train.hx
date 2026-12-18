// Workload for tools/pgo-all.sh. Each target build in this folder compiles the whole standard library for its
// target (common.hxml + the target's packages), so the profile covers typing, the filters, the analyzer and
// that target's generator. interp.hxml also runs main() on the eval interpreter, which is what macros run on.
class Train {
	static function main() {
		var words = [];
		var map = new Map<String, Int>();
		for (i in 0...20000) {
			var w = StringTools.hex(i * 7919 % 65521);
			words.push(w);
			map[w] = (map.exists(w) ? map[w] : 0) + i;
		}
		words.sort(Reflect.compare);
		var buf = new StringBuf();
		for (w in words) if (~/^[0-9A]+$/.match(w)) buf.add(w);
		var json = haxe.Json.stringify({words: words.slice(0, 500), count: Lambda.count(map)});
		var back:Dynamic = haxe.Json.parse(json);
		var list = new haxe.ds.List<Int>();
		for (i in 0...5000) list.add(i * i % 97);
		var sum = Lambda.fold(list, (a, b) -> a + b, 0);
		var e = haxe.EnumTools.getConstructors(haxe.ds.Option);
		trace(buf.length + back.count + sum + e.length + haxe.crypto.Md5.encode(json).length);
	}
}
