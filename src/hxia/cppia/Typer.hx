package hxia.cppia;

import hxia.cppia.ModuleIR;
import hxia.cppia.OpTree;

// What the host's own classes hold and return, for the calls and fields of a module that reach them.
// A name the host does not know is Obj, which every tier treats as "ask the value".
interface HostKinds {
	function field(type:String, name:String):Kind;
	function result(type:String, name:String):Kind;
}

// A class of the module, with its members by name
class ClassShape {
	public final name:String;
	public final superName:Null<String>;
	public final decl:DeclNode;
	public final fields:Map<String, Kind> = new Map();
	public final results:Map<String, Kind> = new Map();
	public final args:Map<String, Array<Kind>> = new Map();

	public function new(name:String, superName:Null<String>, decl:DeclNode) {
		this.name = name;
		this.superName = superName;
		this.decl = decl;
	}
}

// Fills in OpNode.kind over a decoded module, by the rules hxcpp's cppia types an expression with
// (src/hx/cppia/Cppia.cpp, each expression's getType).
class Typer {
	public final classes:Map<String, ClassShape> = new Map();

	final strings:Array<String>;
	final types:Array<String>;
	final host:Null<HostKinds>;
	final vars:Map<Int, Kind> = new Map();

	public function new(tree:ModuleTree, strings:Array<String>, types:Array<String>, ?host:HostKinds) {
		this.strings = strings;
		this.types = types;
		this.host = host;
		for (d in tree.decls)
			if (d.kind != "enum")
				shape(d);
		for (d in tree.decls) {
			for (f in d.fields)
				if (f.body != null)
					visit(f.body);
			if (d.enumMeta != null)
				visit(d.enumMeta);
		}
		if (tree.main != null)
			visit(tree.main);
	}

	public inline function typeName(id:Int):String
		return id >= 0 && id < types.length ? types[id] : "Dynamic";

	public inline function typeKind(id:Int):Kind
		return Kind.ofType(typeName(id));

	function shape(d:DeclNode):Void {
		var superName = d.ints[1] >= 0 && d.ints[1] < types.length && types[d.ints[1]] != "" ? types[d.ints[1]] : null;
		var c = new ClassShape(types[d.ints[0]], superName, d);
		for (f in d.fields)
			switch (f.kind) {
				case "var":
					c.fields.set(strings[f.ints[4]], typeKind(f.ints[5]));
				case "function":
					var name = strings[f.ints[2]];
					c.results.set(name, typeKind(f.ints[3]));
					c.args.set(name, [for (a in f.args) a[1] != 0 ? KObj : typeKind(a[2])]);
				case _:
			}
		classes.set(c.name, c);
	}

	public function fieldKind(type:String, name:String):Kind {
		var c = classes.get(type);
		while (c != null) {
			if (c.fields.exists(name))
				return c.fields.get(name);
			if (c.results.exists(name))
				return KObj;
			if (c.superName == null)
				return KObj;
			type = c.superName;
			c = classes.get(type);
		}
		if (name == "length" && (type == "String" || StringTools.startsWith(type, "Array")))
			return KInt;
		return host != null ? host.field(type, name) : KObj;
	}

	public function resultKind(type:String, name:String):Kind {
		var c = classes.get(type);
		while (c != null) {
			if (c.results.exists(name))
				return c.results.get(name);
			if (c.superName == null)
				return KObj;
			type = c.superName;
			c = classes.get(type);
		}
		var known = builtin(type, name);
		return known != null ? known : host != null ? host.result(type, name) : KObj;
	}

	// The kinds a script function's arguments are declared with, or null when it is not a script one.
	// An optional argument is Obj: it may be null, which its default replaces.
	public function argKinds(type:String, name:String):Null<Array<Kind>> {
		var c = classes.get(type);
		while (c != null) {
			if (c.args.exists(name))
				return c.args.get(name);
			c = c.superName == null ? null : classes.get(c.superName);
		}
		return null;
	}

	// The classes a cpp module calls by hxcpp's own names, which no host declares
	static function builtin(type:String, name:String):Null<Kind> {
		if (type == "String")
			return switch (name) {
				case "charAt" | "substr" | "substring" | "toUpperCase" | "toLowerCase" | "toString": KStr;
				case "indexOf" | "lastIndexOf" | "cca" | "__URLEncode": KInt;
				case _: KObj;
			};
		if (type == "Array" || StringTools.startsWith(type, "Array."))
			return switch (name) {
				case "__unsafe_get" | "__get" | "__unsafe_set" | "__set": Kind.ofItem(type);
				case "push" | "unshift" | "indexOf" | "lastIndexOf" | "__pushPod" | "memcmp": KInt;
				case "remove" | "contains": KBool;
				case "join" | "toString": KStr;
				case _: KObj;
			};
		if (type == "Math")
			return switch (name) {
				case "floor" | "ceil" | "round": KInt;
				case "isNaN" | "isFinite": KBool;
				case _: KFloat;
			};
		if (type == "Std")
			return switch (name) {
				case "int" | "random": KInt;
				case "parseFloat": KFloat;
				case "string": KStr;
				case "isOfType" | "is": KBool;
				case _: KObj;
			};
		// The maps' typed calls (haxe.ds.IntMap and the rest, and haxe.IMap)
		return switch (name) {
			case "getInt": KInt;
			case "getFloat": KFloat;
			case "getBool": KBool;
			case "getString": KStr;
			case "exists" | "remove" if (StringTools.endsWith(type, "Map")): KBool;
			case "toString" if (StringTools.endsWith(type, "Map")): KStr;
			case _: null;
		};
	}

	function visit(n:OpNode):Void {
		switch (n.op) {
			case "FUN":
				for (i in 0...n.ints[1]) {
					var at = 2 + i * 5;
					vars.set(n.ints[at + 1], typeKind(n.ints[at + 3]));
				}
			case "VARDECL", "VARDECLI":
				vars.set(n.ints[1], typeKind(n.ints[3]));
			case "TRY":
				for (i in 0...n.ints[0])
					vars.set(n.ints[1 + i * 4 + 1], typeKind(n.ints[1 + i * 4 + 3]));
			case _:
		}
		for (k in n.kids)
			visit(k);
		n.kind = kindOf(n);
	}

	public function varKind(id:Int):Kind {
		var k = vars.get(id);
		return k == null ? KObj : k;
	}

	function kindOf(n:OpNode):Kind {
		inline function kid(i:Int):Kind
			return n.kids[i].kind;
		return switch (n.op) {
			case "i", "&", "|", "^", "<<", ">>", ">>>", "~", "CASTINT": KInt;
			case "f", "/": KFloat;
			case "s": KStr;
			case "true", "false", "<", ">", "<=", ">=", "==", "!=", "&&", "||", "!", "ISNULL", "NOTNULL", "CASTBOOL": KBool;
			case "VAR": varKind(n.ints[0]);
			case "SET", "+=", "-=", "*=", "/=", "%=", "&=", "|=", "^=", "<<=", ">>=", ">>>=", "++", "+++", "--", "---", "NEG": kid(0);
			case "+":
				if (kid(0) == KStr || kid(1) == KStr) KStr; else if (kid(0).isNumber && kid(1).isNumber) both(n) ? KInt : KFloat; else KObj;
			case "-", "*", "%": both(n) ? KInt : KFloat;
			case "TCAST": typeKind(n.ints[0]);
			case "ARRAYI": Kind.ofItem(typeName(n.ints[0]));
			case "FLINK", "FNAME", "FTHISINST", "FTHISNAME", "FSTATIC": fieldKind(typeName(n.ints[0]), strings[n.ints[1]]);
			case "CALLSTATIC", "CALLMEMBER", "CALLTHIS", "CALLSUPER":
				strings[n.ints[1]] == "__Index" ? KInt : resultKind(typeName(n.ints[0]), strings[n.ints[1]]);
			case "CALLGLOBAL": hxia.Globals.kind(strings[n.ints[0]]);
			case "IFELSE":
				kid(1) == kid(2) ? kid(1) : kid(1).isNumber && kid(2).isNumber ? KFloat : KObj;
			case "BLOCK": n.kids.length == 0 ? KVoid : n.kids[n.kids.length - 1].kind;
			case _: KObj;
		};
	}

	static inline function both(n:OpNode):Bool
		return n.kids[0].kind == KInt && n.kids[1].kind == KInt;
}
