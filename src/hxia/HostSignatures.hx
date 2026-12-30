package hxia;

import hxia.cppia.Kind;
import hxia.cppia.Typer.HostKinds;

// The kinds of the host's own members, from the resource hxia.macro.Signatures writes in the host's
// build. A host built without it still runs scripts: a member then has no known kind, and its values
// are converted where the script stores them.
class HostSignatures implements HostKinds {
	final lines:Map<String, String> = new Map();
	final read:Map<String, {sup:String, fields:Map<String, Kind>, results:Map<String, Kind>, others:Map<String, Bool>, vars:Array<String>}> = new Map();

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
		eachRest((type, mark, name, before) -> {
			var of = rest.get(type);
			if (of == null)
				rest.set(type, of = new Map());
			of.set(mark + name, before);
			restNames.set(name, true);
		});
	}

	public function field(type:String, name:String):Kind
		return find(type, name, true);

	public function result(type:String, name:String):Kind
		return find(type, name, false);

	// Whether a class of the host has a member of that name, itself or from what it extends. Yes for a type
	// nothing is known of: only what is surely missing may keep a script from running
	public function has(type:String, name:String):Bool {
		if (standIns.exists(type))
			type = standIns.get(type);
		if (type == "" || !lines.exists(type))
			return true;
		var c = shape(type);
		if (c.fields.exists(name) || c.results.exists(name) || c.others.exists(name))
			return true;
		for (up in c.sup.split(","))
			if (up != "" && has(up, name))
				return true;
		return false;
	}

	// The functions that take any number of arguments, by class and name, a static's name with a "!", and how many
	// each takes before those
	final rest:Map<String, Map<String, Int>> = new Map();
	final restNames:Map<String, Bool> = new Map();

	// The page's functions of that kind: class, "!" for a static or "", name, and how many come before
	public static function eachRest(work:(String, String, String, Int) -> Void):Void {
		var text = haxe.Resource.getString("hxia.rest");
		if (text != null)
			for (line in text.split("\n")) {
				var parts = line.split(";");
				if (parts.length == 4)
					work(parts[0], parts[1], parts[2], Std.parseInt(parts[3]));
			}
	}

	// Whether any function of that kind has the name
	public function isRestName(name:String):Bool
		return restNames.exists(name);

	// How many arguments a function of the host's takes before those it takes in any number, or -1 for another function.
	// C++ passes these on as one list, js one by one
	public function restOf(type:String, name:String, isStatic:Bool):Int {
		var of = rest.get(type), at = of == null ? null : of.get(isStatic ? "!" + name : name);
		if (at != null)
			return at;
		var c = isStatic || !restNames.exists(name) ? null : shape(type);
		if (c != null)
			for (up in c.sup.split(","))
				if (up != "") {
					var at = restOf(up, name, false);
					if (at >= 0)
						return at;
				}
		return -1;
	}

	// The vars an object of a class of the host holds by that class itself
	public function vars(type:String):Array<String> {
		var c = shape(type);
		return c == null ? [] : c.vars;
	}

	// Whether an object of a class of the host holds a var of that name, by that class or by one it extends
	public function hasVar(type:String, name:String):Bool {
		var c = shape(type);
		if (c == null)
			return false;
		if (c.vars.indexOf(name) >= 0)
			return true;
		for (up in c.sup.split(","))
			if (up != "" && hasVar(up, name))
				return true;
		return false;
	}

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
		c = {sup: parts[1], fields: new Map(), results: new Map(), others: new Map(), vars: []};
		// A static comes marked with a "!", and a property that holds nothing by itself with a "~"
		function plain(n:String):String {
			if (n == "")
				return n;
			if (n.charAt(0) == "!" || n.charAt(0) == "~")
				return n.substr(1);
			c.vars.push(n);
			return n;
		}
		for (n in parts[10].split(","))
			c.others.set(plain(n), true);
		var kinds:Array<Kind> = [KInt, KFloat, KBool, KStr];
		for (i in 0...4) {
			for (n in parts[2 + i].split(","))
				c.fields.set(plain(n), kinds[i]);
			for (n in parts[6 + i].split(","))
				c.results.set(n, kinds[i]);
		}
		read.set(type, c);
		return c;
	}
}
