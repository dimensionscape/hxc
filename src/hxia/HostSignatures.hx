package hxia;

import hxia.cppia.Kind;
import hxia.cppia.Typer.HostKinds;

// The kinds of the host's own members, from the resource hxia.macro.Signatures writes in the host's
// build. A host built without it still runs scripts: a member then has no known kind, and its values
// are converted where the script stores them.
class HostSignatures implements HostKinds {
	final lines:Map<String, String> = new Map();
	final read:Map<String, {sup:String, fields:Map<String, Kind>, results:Map<String, Kind>}> = new Map();

	// Classes a module is given a stand-in for, whose fields are not those of the host's own class:
	// each with the class to ask instead, or "" when nothing is known of it
	final standIns:Map<String, String>;

	// For the interpreter and the sandboxed js, which hand out the Neutral shims
	public static function sandboxed():HostSignatures
		return new HostSignatures([
			for (t in ["StringBuf", "List", "haxe.ds.List", "haxe.io.Bytes", "haxe.io.BytesBuffer", "Sys"]) t => ""
		]);

	public function new(?standIns:Map<String, String>, ?text:String) {
		this.standIns = standIns == null ? [] : standIns;
		if (text == null)
			text = haxe.Resource.getString("hxia.signatures");
		if (text != null)
			for (l in text.split("\n"))
				lines.set(l.substr(0, l.indexOf(";")), l);
	}

	public function field(type:String, name:String):Kind
		return find(type, name, true);

	public function result(type:String, name:String):Kind
		return find(type, name, false);

	function find(type:String, name:String, isField:Bool):Kind {
		if (standIns.exists(type))
			type = standIns.get(type);
		while (type != "") {
			var c = shape(type);
			if (c == null)
				return KObj;
			var k = (isField ? c.fields : c.results).get(name);
			if (k != null)
				return k;
			type = c.sup;
		}
		return KObj;
	}

	function shape(type:String) {
		var c = read.get(type);
		if (c != null)
			return c;
		var l = lines.get(type);
		if (l == null)
			return null;
		var parts = l.split(";");
		c = {sup: parts[1], fields: new Map(), results: new Map()};
		var kinds:Array<Kind> = [KInt, KFloat, KBool, KStr];
		for (i in 0...4) {
			for (n in parts[2 + i].split(","))
				c.fields.set(n, kinds[i]);
			for (n in parts[6 + i].split(","))
				c.results.set(n, kinds[i]);
		}
		read.set(type, c);
		return c;
	}
}
