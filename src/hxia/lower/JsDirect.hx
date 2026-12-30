package hxia.lower;

import hxia.cppia.Kind;
import hxia.cppia.ModuleIR;
import hxia.cppia.OpTree;
import hxia.cppia.Typer;
import hxia.lower.JsLowerer.LowerError;
import hxia.lower.JsValues.*;

// What JsDirect asks of the page while it translates
interface DirectHost extends HostKinds {
	// The js constructor of a host class, or null
	function hostClass(name:String):Dynamic;
	function hostEnum(name:String):Dynamic;
	// Whether a host class has a member of that name. Yes where that is not known
	function has(type:String, name:String):Bool;
	// How many arguments a function of a host class takes before those it takes in any number, or -1 (HostSignatures)
	function restOf(type:String, name:String, isStatic:Bool):Int;
	// Whether any host function of that kind has the name
	function isRestName(name:String):Bool;
	// Whether an object of a host class holds a var of that name
	function hasVar(type:String, name:String):Bool;
}

private class Loop {
	public var label:Null<String> = null;
	// Inside a js `switch`, where a plain `break` would leave the switch
	public var inSwitch:Int = 0;

	public function new() {}
}

// The function being written: its temporaries and its loops
private class Fn {
	public final hoisted:Array<String> = [];
	public final loops:Array<Loop> = [];
	public final result:Kind;
	public final up:Null<Fn>;

	public function new(result:Kind, ?up:Fn) {
		this.result = result;
		this.up = up;
	}
}

// Translates a module into the js that Haxe's own js generator would have written for the same source,
// linked straight into the page's Haxe program: a script class is a Haxe js class, registered beside
// the host's, a script enum a Haxe js enum, and a call to the host is a js call on the host's own
// function. Nothing stands between the two, so nothing is checked: this is for an application's own
// script, never for a mod (JsLowerer keeps the mediated seam and the interpreter's answers).
//
// js has one number, so the Int, Float and Bool a cppia declares are kept by conversions, written only
// where a value of another kind is stored (see Typer).
class JsDirect {
	// Host members the module names and the page does not have
	public final missing:Array<String> = [];

	final strings:Array<String>;
	final types:Array<String>;
	final tree:ModuleTree;
	final typer:Typer;
	final host:DirectHost;

	final names:Map<String, Bool> = new Map();
	final classIds:Map<String, String> = new Map();
	final enumIds:Map<String, String> = new Map();
	final enums:Map<String, DeclNode> = new Map();
	// "Class.member" -> the js name of a static function or a static var
	final staticFuns:Map<String, String> = new Map();
	final staticVars:Map<String, String> = new Map();
	final hostIds:Map<String, String> = new Map();
	// Script fields assigned before the super constructor has run, by the class that declares them
	final early:Map<String, Bool> = new Map();
	var links = new StringBuf();
	var out = new StringBuf();
	var fn = new Fn(KVoid);
	var temps = 0;
	var self = "";

	function new(ir:ModuleIR, tree:ModuleTree, host:DirectHost) {
		this.tree = tree;
		this.host = host;
		strings = [for (b in ir.strings) b.getString(0, b.length)];
		types = [for (b in ir.types) b.getString(0, b.length)];
		typer = new Typer(tree, strings, types, host);
	}

	public static function translate(ir:ModuleIR, tree:ModuleTree, host:DirectHost):{source:String, missing:Array<String>} {
		var t = new JsDirect(ir, tree, host);
		return {source: t.module(), missing: t.missing};
	}

	// ---- names

	function unique(base:String):String {
		var id = ~/[^A-Za-z0-9_$]/g.replace(base, "_");
		var n = id, i = 1;
		while (names.exists(n))
			n = id + "$" + (i++);
		names.set(n, true);
		return n;
	}

	function temp():String {
		var t = "$" + (temps++);
		fn.hoisted.push(t);
		return t;
	}

	static function quote(s:String):String
		return haxe.Json.stringify(s);

	static final plain = ~/^[A-Za-z_$][A-Za-z0-9_$]*$/;

	static function dot(name:String):String
		return plain.match(name) ? "." + name : "[" + quote(name) + "]";

	// Haxe's js generator renames these two on a class, where js functions have their own
	static function staticDot(name:String):String
		return name == "name" || name == "length" ? ".$" + name : dot(name);

	static inline function isArray(t:String):Bool
		return t == "Array" || StringTools.startsWith(t, "Array.");

	function lost(what:String):Void
		if (missing.indexOf(what) < 0)
			missing.push(what);

	// The js name a host class is bound to when the module is linked
	function hostId(type:String):String {
		var id = hostIds.get(type);
		if (id != null)
			return id;
		if (host.hostClass(type) == null)
			lost(type);
		id = unique("H_" + type);
		hostIds.set(type, id);
		links.add("const " + id + " = $host.hostClass(" + quote(type) + ");\n");
		return id;
	}

	function classRef(type:String):String {
		var id = classIds.get(type);
		if (id != null)
			return id;
		id = enumIds.get(type);
		if (id != null)
			return id;
		if (isArray(type))
			type = "Array";
		if (host.hostClass(type) == null && host.hostEnum(type) != null)
			return hostEnumId(type);
		return hostId(type);
	}

	function hostEnumId(type:String):String {
		var id = hostIds.get(type);
		if (id != null)
			return id;
		if (host.hostEnum(type) == null)
			lost(type);
		id = unique("H_" + type);
		hostIds.set(type, id);
		links.add("const " + id + " = $host.hostEnum(" + quote(type) + ");\n");
		return id;
	}

	// ---- the module

	// The classes in the order they are written, a class after the one it extends
	final sorted:Array<DeclNode> = [];

	function module():String {
		begin();
		for (d in sorted)
			classDecl(d);
		return finish();
	}

	function begin():Void {
		for (d in tree.decls) {
			var name = types[d.ints[0]];
			if (d.kind == "enum") {
				enums.set(name, d);
				enumIds.set(name, unique("E_" + name));
				continue;
			}
			classIds.set(name, unique("C_" + name));
			for (f in d.fields) {
				if (f.kind == "var" && f.ints[0] == 1 && f.ints[3] != 1) {
					var n = strings[f.ints[4]];
					staticVars.set(name + "." + n, unique("V_" + name + "$" + n));
				} else if (f.kind == "function" && f.ints[0] == 1 && f.body != null) {
					var n = strings[f.ints[2]];
					if (n == "new")
						continue;
					// A dynamic function may be assigned, so it is a var that holds one
					if (f.ints[1] == 1)
						staticVars.set(name + "." + n, unique("V_" + name + "$" + n));
					else
						staticFuns.set(name + "." + n, unique("S_" + name + "$" + n));
				}
			}
		}
		for (d in tree.decls)
			if (d.kind == "class") {
				findEarly(d);
				for (f in d.fields)
					if (f.kind == "var" && f.ints[0] != 1 && (f.ints[1] == CALLS_ALWAYS || f.ints[2] == CALLS_ALWAYS) && isOverHostVar(types[d.ints[0]], strings[f.ints[4]]))
						overridden.set(strings[f.ints[4]], true);
			}
		for (d in tree.decls)
			if (d.kind == "enum")
				enumDecl(d);
		var done = new Map<String, Bool>();
		function inOrder(d:DeclNode):Void {
			var name = types[d.ints[0]];
			if (done.exists(name))
				return;
			done.set(name, true);
			var c = typer.classes.get(name);
			var sup = c.superName == null ? null : typer.classes.get(c.superName);
			if (sup != null)
				inOrder(sup.decl);
			sorted.push(d);
		}
		for (d in tree.decls)
			if (d.kind != "enum")
				inOrder(d);
	}

	function finish():String {
		for (d in sorted)
			interfaces(d);
		// The order hxcpp boots a cppia in: every class's vars, then every class's __init__
		out.add("return {boot: function(){\n");
		var boot = out;
		var body = new StringBuf();
		out = body;
		fn = new Fn(KVoid);
		for (d in tree.decls)
			for (f in d.fields)
				if (f.kind == "var" && f.ints[0] == 1 && f.ints[3] != 1 && f.body != null) {
					self = types[d.ints[0]];
					body.add(staticVars.get(self + "." + strings[f.ints[4]]) + " = " + as(f.body, typer.typeKind(f.ints[5])) + ";\n");
				}
		for (d in tree.decls) {
			if (d.kind == "enum" && d.enumMeta != null)
				body.add(enumIds.get(types[d.ints[0]]) + ".__meta__ = " + expr(d.enumMeta) + ";\n");
			for (f in d.fields)
				if (f.kind == "function" && f.body != null && strings[f.ints[2]] == "__init__")
					body.add(staticFuns.get(types[d.ints[0]] + ".__init__") + "();\n");
		}
		out = boot;
		hoist();
		out.add(body.toString());
		out.add("}, main: function(){\n");
		fn = new Fn(KVoid);
		if (tree.main != null) {
			var main = expr(tree.main);
			hoist();
			out.add(main + ";\n");
		}
		out.add("}};\n");
		return "(function($host, $std, $global){\n\"use strict\";\n" + JsValues.PRELUDE + PRELUDE + links.toString() + out.toString() + "})";
	}

	function hoist():Void
		if (fn.hoisted.length > 0)
			out.add("var " + fn.hoisted.join(",") + ";\n");

	function enumDecl(d:DeclNode):Void {
		var name = types[d.ints[0]];
		var id = enumIds.get(name);
		var ctors = [], empty = [];
		out.add("const " + id + " = $host.enumType(" + quote(name) + ");\n");
		for (i in 0...d.enumCtors.length) {
			var c = d.enumCtors[i];
			var n = strings[c[0]];
			var ref = id + dot(n);
			ctors.push(ref);
			var tail = "_hx_index:" + i + ", __enum__:" + quote(name) + ", toString:$estr}";
			if (c[1] == 0) {
				empty.push(ref);
				out.add(ref + " = {_hx_name:" + quote(n) + ", " + tail + ";\n");
				continue;
			}
			// Named by place, so ENUMI, which does not say which constructor it reads, needs no lookup
			var ps = [for (k in 0...c[1]) "p" + k];
			out.add(ref + " = function(" + ps.join(",") + "){ return {" + ps.map(p -> p + ":" + p + ", ").join("") + tail + "; };\n");
			out.add(ref + "._hx_name = " + quote(n) + "; " + ref + ".__params__ = [" + ps.map(quote).join(",") + "];\n");
		}
		out.add(id + ".__constructs__ = [" + ctors.join(",") + "]; " + id + ".__empty_constructs__ = [" + empty.join(",") + "];\n");
	}

	static function isVar(f:FieldNode):Bool
		return f.kind == "var" && f.ints[0] != 1 && f.ints[3] != 1;

	// A field is zero before any constructor runs. The constructor of the class that declares it sets
	// that, which gives every instance one js shape; but a subclass may have stored to it before calling
	// the super constructor, and then the store must stay.
	function findEarly(d:DeclNode):Void {
		var c = typer.classes.get(types[d.ints[0]]);
		if (c.superName == null || !typer.classes.exists(c.superName))
			return;
		for (f in d.fields)
			if (f.kind == "function" && f.body != null && strings[f.ints[2]] == "new")
				beforeSuper(f.body.kids[f.body.kids.length - 1], c.superName);
	}

	// Notes what a constructor may store in the order it runs, as far as its super constructor's call.
	// Answers whether that call was made on every way through.
	function beforeSuper(n:OpNode, from:String):Bool {
		return switch (n.op) {
			case "CALLSUPERNEW":
				for (k in n.kids)
					stores(k, from);
				true;
			case "BLOCK":
				for (k in n.kids)
					if (beforeSuper(k, from))
						return true;
				false;
			case "IFELSE":
				stores(n.kids[0], from);
				var yes = beforeSuper(n.kids[1], from), no = beforeSuper(n.kids[2], from);
				yes && no;
			case _:
				stores(n, from);
				false;
		};
	}

	function stores(n:OpNode, from:String):Void {
		// Read or written, by `=` or by `+=`: a field named this early is rare enough not to ask
		if (n.op == "FTHISINST" || n.op == "FTHISNAME") {
			var name = strings[n.ints[1]];
			var c = typer.classes.get(from);
			while (c != null) {
				if (c.fields.exists(name))
					early.set(c.name + "." + name, true);
				c = c.superName == null ? null : typer.classes.get(c.superName);
			}
		}
		// A method called here may store to any of them
		if (n.op == "CALLTHIS" || n.op == "THIS") {
			var c = typer.classes.get(from);
			while (c != null) {
				for (f in c.fields.keys())
					early.set(c.name + "." + f, true);
				c = c.superName == null ? null : typer.classes.get(c.superName);
			}
		}
		for (k in n.kids)
			stores(k, from);
	}

	function classDecl(d:DeclNode):Void {
		var name = types[d.ints[0]];
		var c = typer.classes.get(name);
		var id = classIds.get(name);
		self = name;
		var sup = c.superName == null ? null : classIds.exists(c.superName) ? classIds.get(c.superName) : hostId(c.superName);
		var ctor:Null<FieldNode> = null;
		var zeros = new StringBuf();
		for (f in d.fields) {
			if (isVar(f)) {
				var n = strings[f.ints[4]];
				var z = zero(typer.typeKind(f.ints[5]));
				if (early.exists(name + "." + n))
					zeros.add("if (!$own.call(this, " + quote(n) + ")) ");
				zeros.add("this" + dot(n) + " = " + z + ";\n");
			} else if (f.kind == "function" && f.body != null && strings[f.ints[2]] == "new")
				ctor = f;
		}
		if (d.kind == "interface")
			out.add("function " + id + "(){}\n");
		else if (ctor != null)
			out.add(func(ctor.body, "function " + id, zeros.toString()) + "\n");
		else
			out.add("function " + id + "(){\n" + zeros.toString() + (sup != null ? sup + ".apply(this, arguments);\n" : "") + "}\n");
		out.add("$host.newClass(" + quote(name) + ", " + id + ", " + (sup == null ? "null" : sup) + ", " + (d.kind == "interface") + ");\n");
		if (d.kind == "interface")
			return;
		var proto = "$p";
		out.add("{ const $p = " + id + ".prototype;\n");
		var props = [], statics = [];
		for (f in d.fields)
			switch (f.kind) {
				case "var":
					var n = strings[f.ints[4]];
					// The accessors are ops: C is a call
					var reads = f.ints[1] == CALLS || f.ints[1] == CALLS_ALWAYS, writes = f.ints[2] == CALLS || f.ints[2] == CALLS_ALWAYS;
					if (reads)
						(f.ints[0] == 1 ? statics : props).push("get_" + n);
					if (writes)
						(f.ints[0] == 1 ? statics : props).push("set_" + n);
					if (f.ints[3] == 1) {
						// Such a property is one for code that knows nothing of the object too
						if (f.ints[0] != 1 && overridden.exists(n) && isOverHostVar(name, n))
							out.add("$R.overrides($p, " + quote(n) + ", " + ((reads ? 1 : 0) + (writes ? 2 : 0)) + ");\n");
						else if (f.ints[1] == CALLS_ALWAYS || f.ints[2] == CALLS_ALWAYS)
							out.add("Object.defineProperty(" + (f.ints[0] == 1 ? id : "$p") + ", " + quote(n) + ", {" + (reads ? "get(){ return this" + dot("get_" + n) + "(); }, " : "")
								+ (writes ? "set(v){ this" + dot("set_" + n) + "(v); }, " : "") + "configurable: true});\n");
						continue;
					}
					if (f.ints[0] == 1)
						staticVar(id, n, staticVars.get(name + "." + n), zero(typer.typeKind(f.ints[5])));
					else
						out.add("$p" + dot(n) + " = " + zero(typer.typeKind(f.ints[5])) + ";\n");
				case "function" if (f.body != null):
					var n = strings[f.ints[2]];
					if (n == "new")
						continue;
					if (n == "__init__") {
						fn = new Fn(KVoid);
						var body = block(f.body);
						topLevel.push("function " + staticFuns.get(name + "." + n) + "(){\n" + hoisted() + body + "}\n");
					} else if (f.ints[0] != 1) {
						var rest = restAt(name, n);
						out.add("$p" + dot(n) + " = " + func(f.body, "function", "", false, rest) + ";\n");
						if (rest >= 0)
							out.add("$host.isRest($p" + dot(n) + ", " + rest + ");\n");
					} else if (f.ints[1] == 1)
						staticVar(id, n, staticVars.get(name + "." + n), func(f.body, "function"));
					else {
						var s = staticFuns.get(name + "." + n);
						topLevel.push(func(f.body, "function " + s) + "\n");
						out.add("$def(" + id + ", " + quote(n == "name" || n == "length" ? "$" + n : n) + ", " + s + ");\n");
					}
				case _:
			}
		if (props.length > 0)
			out.add("$props($p, {" + [for (p in props) quote(p) + ":" + quote(p)].join(",") + "});\n");
		if (statics.length > 0)
			out.add("$props(" + id + ", {" + [for (p in statics) quote(p) + ":" + quote(p)].join(",") + "});\n");
		out.add("}\n");
		for (t in topLevel)
			out.add(t);
		topLevel = [];
	}

	static final CALLS = hxia.cppia.OpCodes.byName("C");
	// @:nativeProperty: a read of it by its name alone calls the getter as well
	static final CALLS_ALWAYS = hxia.cppia.OpCodes.byName("V");

	// The names of vars of the page's classes that a script class has a property for (CppReflect.overrides)
	final overridden:Map<String, Bool> = new Map();

	function isOverHostVar(type:String, name:String):Bool {
		var c = typer.classes.get(type);
		while (c != null && c.superName != null && classIds.exists(c.superName))
			c = typer.classes.get(c.superName);
		return c != null && c.superName != null && host.hasVar(c.superName, name);
	}

	var topLevel:Array<String> = [];

	// A static var is a js variable of the module. Reflection and the host see it on the class.
	function staticVar(id:String, name:String, v:String, init:String):Void {
		topLevel.push("var " + v + " = " + init + ";\n");
		var n = name == "name" || name == "length" ? "$" + name : name;
		out.add("Object.defineProperty(" + id + ", " + quote(n) + ", {get: function(){ return " + v + "; }, set: function(v){ " + v
			+ " = v; }, enumerable: true, configurable: true});\n");
	}

	function interfaces(d:DeclNode):Void {
		var list = [for (k in 0...d.ints[2]) types[d.ints[3 + k]]];
		// An interface the page has no class for can be asked for by nobody
		list = list.filter(t -> classIds.exists(t) || host.hostClass(t) != null);
		if (list.length > 0)
			out.add(classIds.get(types[d.ints[0]]) + ".__interfaces__ = [" + list.map(classRef).join(",") + "];\n");
	}

	function hoisted():String
		return fn.hoisted.length > 0 ? "var " + fn.hoisted.join(",") + ";\n" : "";

	// ---- functions and statements

	// FUN ints: [type, argc, then per arg: nameId, id, captured, type, marker], kids: defaults, body
	function func(n:OpNode, head:String, first:String = "", arrow:Bool = false, rest:Int = -1):String {
		fn = new Fn(typer.typeKind(n.ints[0]), fn);
		var args = [], defaults = new StringBuf();
		var at = 2, kid = 0;
		for (_ in 0...n.ints[1]) {
			var a = "L" + n.ints[at + 1];
			args.push(args.length == rest ? "..." + a : a);
			var k = typer.typeKind(n.ints[at + 3]);
			if (n.ints[at + 4] == 1)
				defaults.add("if (" + a + " == null) " + a + " = " + as(n.kids[kid++], k) + ";\n");
			else // Code that knows nothing of the function may leave a number out, or give null for it: C++ makes that 0
				switch (k) {
					case KInt: defaults.add(a + " |= 0;\n");
					case KFloat | KBool: defaults.add("if (" + a + " == null) " + a + " = " + zero(k) + ";\n");
					case _:
				}
			at += 5;
		}
		var body = block(n.kids[n.kids.length - 1]);
		var s = head + "(" + args.join(",") + ")" + (arrow ? " => " : "") + "{\n" + first + hoisted() + defaults.toString() + body + "}";
		fn = fn.up;
		return s;
	}

	// The statements of a node, without braces
	function block(n:OpNode):String {
		if (n.op != "BLOCK")
			return stmt(n);
		var b = new StringBuf();
		for (k in n.kids)
			b.add(stmt(k));
		return b.toString();
	}

	inline function braced(n:OpNode):String
		return "{\n" + block(n) + "}";

	function varHead(ints:Array<Int>):String
		return (ints[2] != 0 ? "let L" : "var L") + ints[1];

	function stmt(n:OpNode):String {
		switch (n.op) {
			case "BLOCK":
				return n.kids.length == 0 ? "" : braced(n) + "\n";
			case "TVARS":
				var b = new StringBuf();
				for (k in n.kids)
					b.add(stmt(k));
				return b.toString();
			case "VARDECL":
				return varHead(n.ints) + " = " + zero(typer.typeKind(n.ints[3])) + ";\n";
			case "VARDECLI":
				var k = typer.typeKind(n.ints[3]);
				if (isStmt(n.kids[0]))
					return varHead(n.ints) + ";\n" + store("L" + n.ints[1], k, n.kids[0]);
				return varHead(n.ints) + " = " + as(n.kids[0], k) + ";\n";
			case "SET" if (n.kids[0].op == "VAR" && isStmt(n.kids[1])):
				return store("L" + n.kids[0].ints[0], n.kids[0].kind, n.kids[1]);
			case "IF":
				return "if (" + expr(n.kids[0]) + ") " + braced(n.kids[1]) + "\n";
			case "IFELSE":
				var no = n.kids[2];
				return "if (" + expr(n.kids[0]) + ") " + braced(n.kids[1]) + " else "
					+ (no.op == "IF" || no.op == "IFELSE" ? stmt(no) : braced(no) + "\n");
			case "WHILE":
				var loop = new Loop();
				fn.loops.push(loop);
				var body = braced(n.kids[1]);
				fn.loops.pop();
				var label = loop.label == null ? "" : loop.label + ": ";
				return n.ints[0] == 1 ? label + "while (" + expr(n.kids[0]) + ") " + body + "\n"
					: label + "do " + body + " while (" + expr(n.kids[0]) + ");\n";
			case "BREAK":
				var loop = fn.loops[fn.loops.length - 1];
				if (loop.inSwitch == 0)
					return "break;\n";
				if (loop.label == null)
					loop.label = "$l" + (temps++);
				return "break " + loop.label + ";\n";
			case "CONTINUE":
				return "continue;\n";
			case "RETURN":
				return "return;\n";
			case "RETVAL":
				if (isStmt(n.kids[0]))
					return store(null, fn.result, n.kids[0]);
				return "return " + as(n.kids[0], fn.result) + ";\n";
			case "THROW":
				return "throw " + expr(n.kids[0]) + ";\n";
			case "SWITCH":
				return switchOn(n, braced);
			case "TRY":
				return tryOn(n, braced);
			case "+++":
				return crement(n, "++") + ";\n";
			case "---":
				return crement(n, "--") + ";\n";
			// A cast of a call that is there for its effect
			case "CASTINT", "CASTBOOL", "TOINTERFACE", "TOINTERFACEARRAY", "TODATAARRAY", "TODYNARRAY":
				return stmt(n.kids[0]);
			case "NULL", "i", "f", "s", "true", "false", "VAR", "THIS":
				return "";
			case "OBJDEF":
				return "(" + expr(n) + ");\n";
			case _:
				return expr(n) + ";\n";
		}
	}

	// A value that js can only write as statements
	static function isStmt(n:OpNode):Bool {
		return switch (n.op) {
			case "SWITCH", "TRY", "WHILE", "IF": true;
			case "BLOCK": n.kids.length != 1 || isStmt(n.kids[0]);
			case "IFELSE": isStmt(n.kids[1]) || isStmt(n.kids[2]) || leaves(n.kids[1]) || leaves(n.kids[2]);
			case _: leaves(n);
		};
	}

	static function leaves(n:OpNode):Bool
		return switch (n.op) {
			case "RETVAL", "RETURN", "THROW", "BREAK", "CONTINUE", "TVARS": true;
			case _: false;
		};

	// Statements that leave the value of `n` in a variable, or return it when there is none
	function store(to:Null<String>, k:Kind, n:OpNode):String {
		var into = braced;
		function leaf(n:OpNode):String {
			if (n.op == "BLOCK" && n.kids.length > 0) {
				var b = new StringBuf();
				b.add("{\n");
				for (i in 0...n.kids.length - 1)
					b.add(stmt(n.kids[i]));
				b.add(store(to, k, n.kids[n.kids.length - 1]));
				b.add("}");
				return b.toString();
			}
			return "{\n" + store(to, k, n) + "}";
		}
		into = leaf;
		return switch (n.op) {
			case "BLOCK" if (n.kids.length > 0): into(n) + "\n";
			case "IFELSE" if (isStmt(n)):
				"if (" + expr(n.kids[0]) + ") " + into(n.kids[1]) + " else " + into(n.kids[2]) + "\n";
			case "SWITCH": switchOn(n, into);
			case "TRY": tryOn(n, into);
			case _ if (leaves(n) || n.op == "WHILE" || n.op == "IF" || n.op == "BLOCK"): stmt(n);
			case _: (to == null ? "return " : to + " = ") + as(n, k) + ";\n";
		};
	}

	static function isConst(n:OpNode):Bool
		return n.op == "i" || n.op == "s" || (n.op == "NEG" && n.kids[0].op == "i");

	// SWITCH ints=[caseCount, hasDefault, nValues per case]; kids=[cond, (values, body) per case, default]
	function switchOn(n:OpNode, into:OpNode->String):String {
		var count = n.ints[0];
		var values = [], bodies = [];
		var at = 1;
		for (i in 0...count) {
			values.push([for (_ in 0...n.ints[2 + i]) n.kids[at++]]);
			bodies.push(n.kids[at++]);
		}
		var other = n.ints[1] == 1 ? n.kids[at] : null;
		var on = n.kids[0];
		var b = new StringBuf();
		// js compares a case by ===, which is right only where neither side can be of another kind
		if ((on.kind == KInt || on.kind == KStr) && Lambda.foreach(values, l -> Lambda.foreach(l, v -> isConst(v) && v.kind == on.kind))) {
			var loop = fn.loops[fn.loops.length - 1];
			if (loop != null)
				loop.inSwitch++;
			b.add("switch (" + expr(on) + ") {\n");
			for (i in 0...count) {
				for (v in values[i])
					b.add("case " + expr(v) + ": ");
				b.add(into(bodies[i]) + " break;\n");
			}
			if (other != null)
				b.add("default: " + into(other) + "\n");
			b.add("}\n");
			if (loop != null)
				loop.inSwitch--;
			return b.toString();
		}
		var t = temp();
		b.add(t + " = " + expr(on) + ";\n");
		for (i in 0...count) {
			b.add((i == 0 ? "if (" : " else if (") + [for (v in values[i]) t + " == " + expr(v)].join(" || ") + ") " + into(bodies[i]));
		}
		if (other != null)
			b.add((count == 0 ? "" : " else ") + into(other));
		b.add("\n");
		return b.toString();
	}

	// TRY ints=[count, per catch: nameId id captured type]; kids=[block, catch bodies]
	function tryOn(n:OpNode, into:OpNode->String):String {
		var e = "$e" + (temps++), raw = "$r" + (temps++);
		var b = new StringBuf();
		b.add("try " + into(n.kids[0]) + " catch (" + e + ") {\nconst " + raw + " = $raw(" + e + ");\n");
		var all = false;
		for (i in 0...n.ints[0]) {
			var at = 1 + i * 4;
			var type = typer.typeName(n.ints[at + 3]);
			var test = isTest(raw, type);
			var body = into(n.kids[1 + i]);
			b.add((i == 0 ? "" : " else ") + (test == null ? "" : "if (" + test + ") ") + "{ " + (n.ints[at + 2] != 0 ? "let" : "var") + " L"
				+ n.ints[at + 1] + " = " + raw + ";\n" + body + "}");
			if (test == null) {
				all = true;
				break;
			}
		}
		if (!all)
			b.add((n.ints[0] == 0 ? "" : " else ") + "throw " + e + ";");
		b.add("\n}\n");
		return b.toString();
	}

	// Whether a js value `v`, written once or twice, is of a type; null when it always is
	function isTest(v:String, type:String):Null<String> {
		if (isArray(type))
			return "Array.isArray(" + v + ")";
		return switch (type) {
			case "Dynamic" | "Any" | "": null;
			case "String": "typeof " + v + " === \"string\"";
			case "int" | "Int": "$isInt(" + v + ")";
			case "Float": "typeof " + v + " === \"number\"";
			case "bool" | "Bool": "typeof " + v + " === \"boolean\"";
			case _:
				if (enumIds.exists(type) || (!classIds.exists(type) && host.hostClass(type) == null && host.hostEnum(type) != null))
					"$isEnum(" + v + ", " + quote(type) + ")";
				else if (isInterface(type)) "$host.isOf(" + v + ", " + classRef(type) + ")";
				else v + " instanceof " + classRef(type);
		};
	}

	function isInterface(type:String):Bool {
		var c = typer.classes.get(type);
		if (c != null)
			return c.decl.kind == "interface";
		var h = host.hostClass(type);
		return h == null || h.__isInterface__ == true || !Reflect.isFunction(h);
	}

	// ---- values

	function as(n:OpNode, k:Kind):String {
		if (n.kind == k)
			return expr(n);
		if (n.op == "NULL")
			return zero(k);
		if (k == KInt && n.op == "CALLMEMBER" && strings[n.ints[1]] == "charCodeAt" && types[n.ints[0]] == "String")
			return "(" + expr(n.kids[0]) + ".charCodeAt(" + expr(n.kids[1]) + ") | 0)";
		return conv(expr(n), n.kind, k);
	}

	// A piece of a string sum: js would print undefined for what C++ prints as null
	function piece(e:String, k:Kind, n:Null<OpNode>):String {
		if (k == KStr && n != null)
			switch (n.op) {
				case "s", "+": return e;
				case "CALLSTATIC" if (types[n.ints[0]] == "Std"): return e;
				case "CALLMEMBER" if (types[n.ints[0]] == "String" || isArray(types[n.ints[0]])): return e;
				case _:
			}
		return text(e, k);
	}

	function binary(op:String, a:String, ak:Kind, an:Null<OpNode>, b:String, bk:Kind, bn:Null<OpNode>):String
		return op == "+" && (ak == KStr || bk == KStr) ? "(" + piece(a, ak, an) + " + " + piece(b, bk, bn) + ")" : arithmetic(op, a, ak, b, bk);

	// Somewhere a value is stored. `first` holds the steps that must run once before it is read.
	function place(n:OpNode):{first:String, ref:String} {
		function once(k:OpNode, steps:Array<String>):String {
			switch (k.op) {
				case "VAR", "THIS", "i", "s": return expr(k);
				case _:
			}
			var t = temp();
			steps.push(t + " = " + expr(k));
			return t;
		}
		var steps = [];
		var ref = switch (n.op) {
			case "VAR": "L" + n.ints[0];
			case "FLINK", "FNAME": once(n.kids[0], steps) + dot(strings[n.ints[1]]);
			case "FTHISINST", "FTHISNAME": "this" + dot(strings[n.ints[1]]);
			case "FSTATIC": staticRef(types[n.ints[0]], strings[n.ints[1]]);
			case "ARRAYI":
				var a = once(n.kids[0], steps);
				a + "[" + once(n.kids[1], steps) + "]";
			case _: throw new LowerError("cannot store to '" + n.op + "'");
		};
		return {first: steps.length == 0 ? "" : steps.join(", ") + ", ", ref: ref};
	}

	function staticRef(type:String, name:String):String {
		var key = type + "." + name;
		var v = staticVars.get(key);
		if (v != null)
			return v;
		v = staticFuns.get(key);
		if (v != null)
			return v;
		if (type == "Math")
			switch (name) {
				case "NaN": return "NaN";
				case "POSITIVE_INFINITY": return "Infinity";
				case "NEGATIVE_INFINITY": return "(-Infinity)";
				case "PI": return "Math.PI";
				// Haxe writes these in place on js, so Math has none to hand out as a value
				case "ffloor": return "Math.floor";
				case "fceil": return "Math.ceil";
				case "fround": return "Math.round";
				case _:
			}
		if (classIds.exists(type)) {
			lost(key);
			return classIds.get(type) + staticDot(name);
		}
		var h = host.hostClass(type);
		if (h != null && !hasMember(name == "name" || name == "length" ? "$" + name : name, h))
			lost(key);
		return hostId(type) + staticDot(name);
	}

	static inline function hasMember(name:String, o:Dynamic):Bool
		return js.Syntax.code("({0} in {1})", name, o);

	// The value read from a place. An item past the end, or a map's missing one, is not a number in js.
	function read(n:OpNode, ref:String):String {
		if (n.op == "ARRAYI")
			return item(ref, n.kind);
		return n.kind == KInt && isHostField(n) ? "(" + ref + " | 0)" : ref;
	}

	function isHostField(n:OpNode):Bool
		return switch (n.op) {
			case "FLINK", "FNAME": strings[n.ints[1]] != "length" && !typer.classes.exists(typer.typeName(n.ints[0]));
			case _: false;
		};

	function modify(n:OpNode):String {
		var to = n.kids[0], by = n.kids[1];
		var p = place(to);
		var op = n.op.substr(0, n.op.length - 1);
		var sum = binary(op, read(to, p.ref), to.kind, to, expr(by), by.kind, by);
		return "(" + p.first + p.ref + " = " + conv(sum, Kind.resultOf(op, to.kind, by.kind), to.kind) + ")";
	}

	// The three-letter ops yield the value from before
	function crement(n:OpNode, op:String):String {
		var to = n.kids[0];
		var p = place(to);
		var by = op.charAt(0);
		var was = read(to, p.ref);
		if (op.length == 2)
			return "(" + p.first + p.ref + " = " + (to.kind == KInt ? "(" + was + " " + by + " 1 | 0)" : conv(was, to.kind, KFloat) + " " + by + " 1") + ")";
		if (to.kind == KInt && p.first == "")
			return "((" + p.ref + " = (" + was + " " + by + " 1 | 0)) " + (by == "+" ? "-" : "+") + " 1 | 0)";
		var t = temp();
		return "(" + p.first + t + " = " + conv(was, to.kind, to.kind == KInt ? KInt : KFloat) + ", " + p.ref + " = "
			+ (to.kind == KInt ? "(" + t + " " + by + " 1 | 0)" : t + " " + by + " 1") + ", " + t + ")";
	}

	// How many arguments a method takes before those it takes in any number, or -1. A script's class writes one in the
	// place of the page's as the page does, since both call it
	function restAt(type:String, name:String):Int {
		if (!host.isRestName(name))
			return -1;
		var c = typer.classes.get(type);
		while (c != null) {
			// One of its own takes its list as any other argument
			if (name == "new" && Lambda.exists(c.decl.fields, f -> f.kind == "function" && strings[f.ints[2]] == "new"))
				return -1;
			for (k in 0...c.decl.ints[2]) {
				var at = restAt(types[c.decl.ints[3 + k]], name);
				if (at >= 0)
					return at;
			}
			if (c.superName == null)
				return -1;
			type = c.superName;
			c = typer.classes.get(type);
		}
		return host.restOf(type, name, false);
	}

	// `rest` is where the list stands that the function takes one by one
	function args(kids:Array<OpNode>, from:Int, ?kinds:Array<Kind>, rest:Int = -1):String {
		var l = [];
		for (i in from...kids.length) {
			var k = kids[i];
			if (i - from == rest) {
				if (k.op == "ADEF")
					for (item in k.kids)
						l.push(as(item, Kind.ofItem(typer.typeName(k.ints[0]))));
				else
					l.push("..." + expr(k));
				continue;
			}
			l.push(kinds != null && i - from < kinds.length && kinds[i - from] != KObj ? as(k, kinds[i - from]) : expr(k));
		}
		return l.join(", ");
	}

	function expr(n:OpNode):String {
		inline function kid(i:Int):String
			return expr(n.kids[i]);
		switch (n.op) {
			case "i":
				return n.ints[0] < 0 ? "(" + n.ints[0] + ")" : "" + n.ints[0];
			case "f":
				var f = strings[n.ints[0]];
				return StringTools.startsWith(f, "-") ? "(" + f + ")" : f;
			case "s": return quote(strings[n.ints[0]]);
			case "true": return "true";
			case "false": return "false";
			case "NULL": return "null";
			case "THIS": return "this";
			case "VAR": return "L" + n.ints[0];
			case "SET":
				var to = n.kids[0];
				if (to.op == "VAR")
					return "(L" + to.ints[0] + " = " + as(n.kids[1], to.kind) + ")";
				if (to.op == "FNAME" && overridden.exists(strings[to.ints[1]]) && isUnknown(typer.typeName(to.ints[0])))
					return "$set(" + expr(to.kids[0]) + ", " + quote(strings[to.ints[1]]) + ", " + as(n.kids[1], to.kind) + ")";
				var ref = switch (to.op) {
					case "FLINK", "FNAME": expr(to.kids[0]) + dot(strings[to.ints[1]]);
					case "ARRAYI": expr(to.kids[0]) + "[" + as(to.kids[1], KInt) + "]";
					case _: place(to).ref;
				};
				var v = as(n.kids[1], to.kind);
				if (to.op == "ARRAYI" && types[to.ints[0]] == "Array.unsigned char")
					v = "(" + v + " & 255)";
				// C++ fills the items that a write skips, which js leaves out
				if (to.op == "ARRAYI" && to.kind != KObj && to.kind != KStr)
					return "$put(" + expr(to.kids[0]) + ", " + as(to.kids[1], KInt) + ", " + v + ", " + zero(to.kind) + ")";
				return "(" + ref + " = " + v + ")";
			case "+", "-", "*", "/", "%", "&", "|", "^", "<<", ">>", ">>>":
				return binary(n.op, kid(0), n.kids[0].kind, n.kids[0], kid(1), n.kids[1].kind, n.kids[1]);
			case "<", ">", "<=", ">=":
				return order(n.op, kid(0), n.kids[0].kind, kid(1), n.kids[1].kind);
			case "==", "!=":
				return equality(n.op, kid(0), n.kids[0].kind, kid(1), n.kids[1].kind, n.kids[0].op == "NULL" || n.kids[1].op == "NULL");
			case "&&", "||":
				return "(" + kid(0) + " " + n.op + " " + kid(1) + ")";
			case "NEG":
				return n.kind == KInt ? "(-" + kid(0) + " | 0)" : "(-" + conv(kid(0), n.kind, KFloat) + ")";
			case "!": return "!" + kid(0);
			case "~": return "(~" + kid(0) + ")";
			case "+=", "-=", "*=", "/=", "%=", "&=", "|=", "^=", ">>=", ">>>=", "<<=":
				return modify(n);
			case "++", "--", "+++", "---":
				return crement(n, n.op);
			case "ISNULL": return "(" + kid(0) + " == null)";
			case "NOTNULL": return "(" + kid(0) + " != null)";
			case "CASTINT": return as(n.kids[0], KInt);
			case "CASTBOOL": return as(n.kids[0], KBool);
			case "CAST", "TOINTERFACE", "TOINTERFACEARRAY", "TODATAARRAY", "TODYNARRAY": return kid(0);
			case "TCAST": return checked(n);
			case "IFELSE":
				if (isStmt(n))
					return inPlace(n);
				return "(" + kid(0) + " ? " + as(n.kids[1], n.kind) + " : " + as(n.kids[2], n.kind) + ")";
			case "BLOCK":
				if (n.kids.length == 1 && !isStmt(n.kids[0]))
					return kid(0);
				return inPlace(n);
			case "SWITCH", "TRY", "WHILE", "IF", "THROW":
				return inPlace(n);
			case "FUN":
				return "(" + func(n, "", "", true) + ")";
			case "ADEF":
				var k = Kind.ofItem(typer.typeName(n.ints[0]));
				return "[" + [for (v in n.kids) k == KObj ? expr(v) : as(v, k)].join(", ") + "]";
			case "ARRAYI":
				return item(kid(0) + "[" + kid(1) + "]", n.kind);
			case "OBJDEF":
				var names = [for (i in 0...n.ints[0]) strings[n.ints[1 + i]]];
				// js would move a number to the front
				if (names.length > 1 && Lambda.exists(names, name -> ~/^[0-9]+$/.match(name)))
					return "$R.object([" + names.map(quote).join(", ") + "], [" + args(n.kids, 0) + "])";
				return "{" + [for (i in 0...names.length) quote(names[i]) + ": " + expr(n.kids[i])].join(", ") + "}";
			case "POSINFO":
				return "{fileName:" + quote(strings[n.ints[0]]) + ", lineNumber:" + n.ints[1] + ", className:" + quote(strings[n.ints[2]])
					+ ", methodName:" + quote(strings[n.ints[3]]) + "}";
			case "CLASSOF": return classRef(typer.typeName(n.ints[0]));
			case "FSTATIC":
				var t = types[n.ints[0]], m = strings[n.ints[1]];
				var ref = staticRef(t, m);
				if (!classIds.exists(t) && host.restOf(t, m, true) >= 0)
					return "$listed(" + ref + ")";
				return n.kind == KInt && !typer.classes.exists(t) ? "(" + ref + " | 0)" : ref;
			case "FTHISINST", "FTHISNAME": return member("this", typer.typeName(n.ints[0]), strings[n.ints[1]], n);
			case "FLINK", "FNAME": return member(kid(0), typer.typeName(n.ints[0]), strings[n.ints[1]], n);
			case "NEW": return make(n);
			case "FENUM": return enumRef(types[n.ints[0]], strings[n.ints[1]]);
			case "CREATEENUM": return enumRef(types[n.ints[0]], strings[n.ints[1]]) + "(" + args(n.kids, 0) + ")";
			case "ENUMI":
				var t = types[n.ints[0]];
				return enums.exists(t) ? kid(0) + ".p" + n.ints[1] : "$param(" + kid(0) + ", " + n.ints[1] + ")";
			case "CALL": return call(n);
			case "CALLSTATIC": return callStatic(n);
			case "CALLMEMBER": return callMember(n, kid(0), 1);
			case "CALLTHIS": return callMember(n, "this", 0);
			case "CALLSUPER":
				var t = types[n.ints[0]], m = strings[n.ints[1]];
				if (!classIds.exists(t))
					onHost(t, m);
				return classRef(t) + ".prototype" + dot(m) + ".call(this" + comma(args(n.kids, 0, typer.argKinds(t, m), restAt(t, m))) + ")";
			case "CALLSUPERNEW":
				var t = types[n.ints[0]];
				return classRef(t) + ".call(this" + comma(args(n.kids, 0, typer.argKinds(t, "new"), restAt(t, "new"))) + ")";
			case "CALLGLOBAL": return callGlobal(n);
			case _:
				throw new LowerError("op '" + n.op + "' is not translated");
		}
	}

	function callGlobal(n:OpNode):String {
		var name = strings[n.ints[0]];
		if (name == "__hxcpp_function_arg_count" && n.kids.length == 1)
			return hostId("hxcpp.FunctionArgs") + ".count(" + args(n.kids, 0) + ")";
		if (!hxia.Globals.has(name, n.kids.length))
			throw new LowerError("the global function '" + name + "' is not one a script can call here");
		var given = [for (i in 0...n.kids.length) i == 0 ? expr(n.kids[i]) : as(n.kids[i], hxia.Globals.argKind(name, i))];
		return switch (name) {
			case "__time_stamp": hostId("$globals") + ".stamp()";
			case "__time_stamp_ms": "(" + hostId("$globals") + ".stamp() * 1000)";
			case "__hxcpp_memory_get_byte": "(" + given[0] + "[" + given[1] + "] << 24 >> 24)";
			case "__hxcpp_memory_set_byte": "(" + given[0] + "[" + given[1] + "] = " + given[2] + " & 255)";
			case _:
				// __hxcpp_memory_get_ui16 is getUi16 there. A whole number has 32 bits either way
				var parts = name.substr("__hxcpp_memory_".length).split("_"), what = parts[1] == "ui32" ? "i32" : parts[1];
				if (parts[0] == "set" && what == "ui16")
					what = "i16";
				hostId("$globals") + "." + parts[0] + what.charAt(0).toUpperCase() + what.substr(1) + "(" + given.join(", ") + ")";
		};
	}

	static inline function comma(s:String):String
		return s == "" ? "" : ", " + s;

	// A value that takes statements to work out, as a function called on the spot
	function inPlace(n:OpNode):String {
		if (escapes(n, 0))
			throw new LowerError("a value that leaves its function is not translated (" + n.op + " in " + self + ")");
		fn = new Fn(n.kind, fn);
		var body = store(null, n.kind, n);
		var s = "(() => {\n" + hoisted() + body + "})()";
		fn = fn.up;
		return s;
	}

	static function escapes(n:OpNode, loops:Int):Bool {
		switch (n.op) {
			case "RETVAL", "RETURN": return true;
			case "BREAK", "CONTINUE": return loops == 0;
			case "FUN": return false;
			case "WHILE": loops++;
			case _:
		}
		for (k in n.kids)
			if (escapes(k, loops))
				return true;
		return false;
	}

	function checked(n:OpNode):String {
		var type = typer.typeName(n.ints[0]);
		var k = n.kids[0];
		var kind = Kind.ofType(type);
		if (kind != KObj && kind != KVoid)
			return castTo(kind, expr(k), k.kind);
		if (type == "Dynamic" || type == "Any" || type == "" || isArray(type))
			return expr(k);
		if (!classIds.exists(type) && host.hostClass(type) == null)
			return expr(k);
		return "$cast(" + expr(k) + ", " + classRef(type) + ")";
	}

	// Whether a member of a type is a method: true, false, or null where only the value can say
	function isMethod(type:String, name:String):Null<Bool> {
		var c = typer.classes.get(type);
		while (c != null) {
			if (c.fields.exists(name))
				return false;
			if (c.results.exists(name))
				return true;
			if (c.superName == null)
				return null;
			type = c.superName;
			c = typer.classes.get(type);
		}
		if (type == "String" || isArray(type))
			return name != "length";
		var h = host.hostClass(type);
		if (h == null || h.prototype == null || h.__isInterface__ == true)
			return null;
		if (Reflect.isFunction(js.Syntax.code("{0}[{1}]", h.prototype, name)))
			return true;
		return false;
	}

	function member(on:String, type:String, name:String, n:OpNode):String {
		if (overridden.exists(name) && isUnknown(type))
			return conv("$field($some(" + on + "), " + quote(name) + ")", KObj, n.kind);
		if (n.kind == KObj && (name == "name" || OF_JS.indexOf(name) >= 0) && isUnknown(type))
			return name == "name" ? "$name(" + on + ")" : "$field($some(" + on + "), " + quote(name) + ")";
		var m = isMethod(type, name);
		if (m == false || n.kind != KObj)
			return read(n, on + dot(name));
		if (type == "String" || isArray(type))
			return "$native(" + on + ", " + quote(name) + ")";
		var t = on;
		var set = on;
		if (on != "this" && !~/^L[0-9]+$/.match(on)) {
			t = temp();
			set = t + " = " + on;
		}
		return "$member(" + set + ", " + t + dot(name) + ", " + quote(name) + ")";
	}

	function make(n:OpNode):String {
		var t = types[n.ints[0]];
		if (isArray(t))
			return "[]";
		if (t == "String")
			return expr(n.kids[0]);
		return "new " + classRef(t) + "(" + args(n.kids, 0, typer.argKinds(t, "new"), restAt(t, "new")) + ")";
	}

	function enumRef(type:String, name:String):String {
		var id = enumIds.get(type);
		if (id == null) {
			id = hostEnumId(type);
			var e = host.hostEnum(type);
			if (e != null && !hasMember(name, e))
				lost(type + "." + name);
		}
		return id + dot(name);
	}

	// Notes the fields of host classes a class of the module names and the page does not have. js answers
	// undefined for one, so the app would go on with a wrong value and stop somewhere else
	public function fields(d:DeclNode):Void {
		for (f in d.fields)
			fieldsIn(f.body);
	}

	public function fieldsIn(n:Null<OpNode>):Void {
		if (n == null)
			return;
		switch (n.op) {
			case "FLINK", "FNAME", "FTHISINST", "FTHISNAME":
				var type = typer.typeName(n.ints[0]), name = strings[n.ints[1]];
				var c = typer.classes.get(type);
				while (c != null && !c.fields.exists(name) && !c.results.exists(name)) {
					type = c.superName;
					c = type == null ? null : typer.classes.get(type);
					if (type == null)
						break;
				}
				if (c == null && type != null && type != "String" && !isArray(type) && !host.has(type, name))
					lost(type + "." + name);
			case _:
		}
		for (k in n.kids)
			fieldsIn(k);
	}

	// Notes a method the module calls on a host class that does not have it
	function onHost(type:String, name:String):Void {
		var h = host.hostClass(type);
		if (h == null || h.prototype == null)
			return;
		// js keeps nothing of an interface's methods
		if (h.__isInterface__ == true ? !host.has(type, name) : !hasMember(name, h.prototype))
			lost(type + "." + name);
	}

	function hostResult(e:String, n:OpNode):String
		return n.kind == KInt ? "(" + e + " | 0)" : e;

	// A value called. One read from a field is called on its object: a closure pays no heed, and a
	// function of a host's plain object, such as a map's iterator, uses its js this
	function call(n:OpNode):String {
		var f = n.kids[0];
		var on = switch (f.op) {
			case "FLINK", "FNAME": expr(f.kids[0]);
			case "FTHISINST", "FTHISNAME": "this";
			case _: return expr(f) + "(" + args(n.kids, 1) + ")";
		};
		var type = typer.typeName(f.ints[0]), name = strings[f.ints[1]];
		if (byName(name) && isUnknown(type))
			return "$dyn(" + on + ", " + quote(name) + ", [" + args(n.kids, 1) + "])";
		return on + dot(name) + "(" + args(n.kids, 1, restAt(type, name)) + ")";
	}

	// Whether a call on a value that nobody knows the type of has to look at the value
	function byName(name:String):Bool
		return NATIVE.indexOf(name) >= 0 || OF_JS.indexOf(name) >= 0 || host.isRestName(name);

	function callStatic(n:OpNode):String {
		var type = types[n.ints[0]], name = strings[n.ints[1]];
		var key = type + "." + name;
		var f = staticFuns.get(key);
		if (f == null)
			f = staticVars.get(key);
		if (f != null)
			return f + "(" + args(n.kids, 0, typer.argKinds(type, name)) + ")";
		switch (type) {
			case "Std":
				switch (name) {
					case "int": return "(" + expr(n.kids[0]) + " | 0)";
					case "string": return "$str(" + expr(n.kids[0]) + ")";
					case "parseInt": return "$parseInt(" + expr(n.kids[0]) + ")";
					case "isOfType", "is":
						if (n.kids[1].op == "CLASSOF") {
							var t = typer.typeName(n.kids[1].ints[0]);
							if (t == "Class" || t == "Enum")
								return "$host.isOf(" + expr(n.kids[0]) + ", " + classRef(t) + ")";
							var v = expr(n.kids[0]);
							var test = isTest("$t", t);
							if (test == null)
								return "(" + v + " != null)";
							if (~/^L[0-9]+$/.match(v))
								return "(" + isTest(v, t) + ")";
							return "(" + isTest("(" + v + ")", t) + ")";
						}
					case _:
				}
			case "Math":
				switch (name) {
					case "floor", "ceil": return "(Math." + name + "(" + as(n.kids[0], KFloat) + ") | 0)";
					case "round": return "(Math.floor(" + as(n.kids[0], KFloat) + " + 0.5) | 0)";
					case "ffloor": return "Math.floor(" + as(n.kids[0], KFloat) + ")";
					case "fceil": return "Math.ceil(" + as(n.kids[0], KFloat) + ")";
					case "fround": return "Math.floor(" + as(n.kids[0], KFloat) + " + 0.5)";
					case "isNaN", "isFinite": return name + "(" + as(n.kids[0], KFloat) + ")";
					case _: return "Math." + name + "(" + [for (k in n.kids) as(k, KFloat)].join(", ") + ")";
				}
			case "String" if (name == "fromCharCode"):
				return "String.fromCodePoint(" + expr(n.kids[0]) + ")";
			case "Reflect" if (name == "field"):
				return "$field(" + args(n.kids, 0) + ")";
			case "Type" if (name == "getClass"):
				return "$class(" + args(n.kids, 0) + ")";
			case "haxe.io.Bytes" if (name == "ofData"):
				return hostId("$bytes") + ".ofData(" + args(n.kids, 0) + ")";
			case "Date" if (name == "now"):
				return "new Date()";
			case "Date" if (name == "fromString"):
				return "$host.dateOf(" + expr(n.kids[0]) + ")";
			case "Date" if (name == "fromTime"):
				return "new Date(" + as(n.kids[0], KFloat) + ")";
			case INT64:
				// The module passes an Int where the page's Int64 wants its two halves
				return hostResult(staticRef(type, name) + "("
					+ [for (i in 0...n.kids.length) takesInt(name, i) ? expr(n.kids[i]) : "$host.int64(" + expr(n.kids[i]) + ")"].join(", ") + ")", n);
			case _:
		}
		return hostResult(staticRef(type, name) + "(" + args(n.kids, 0, classIds.exists(type) ? -1 : host.restOf(type, name, true)) + ")", n);
	}

	static inline final INT64 = "haxe._Int64.Int64_Impl_";

	// Whether an argument of a function of Int64 is anything but an Int64 itself
	static function takesInt(name:String, i:Int):Bool
		return switch (name) {
			case "make" | "ofInt" | "parseString" | "fromFloat" | "isInt64" | "is": true;
			case "shl" | "shr" | "ushr": i == 1;
			case _: i == 1 ? StringTools.endsWith(name, "Int") : i == 0 && StringTools.startsWith(name, "int");
		};

	function callMember(n:OpNode, on:String, from:Int):String {
		var type = typer.typeName(n.ints[0]), name = strings[n.ints[1]];
		if (name == "__Index")
			return on + "._hx_index";
		var kids = n.kids.slice(from);
		if (type == "String")
			return onString(on, name, kids);
		if (isArray(type))
			return onArray(on, name, kids, Kind.ofItem(type));
		var kinds = typer.argKinds(type, name);
		if (kinds != null)
			return on + dot(name) + "(" + args(kids, 0, kinds, restAt(type, name)) + ")";
		if (StringTools.endsWith(type, "Map"))
			switch (name) {
				case "setInt", "setFloat", "setBool", "setString", "setInt64", "setObject":
					return on + ".set(" + args(kids, 0) + ")";
				case "getInt": return "(" + on + ".get(" + args(kids, 0) + ") | 0)";
				case "getFloat": return "$f(" + on + ".get(" + args(kids, 0) + "))";
				case "getBool": return "!!" + on + ".get(" + args(kids, 0) + ")";
				case "getString", "getInt64", "getObject": return on + ".get(" + args(kids, 0) + ")";
				case _:
			}
		if (type == "haxe.io.Bytes" && name == "getData")
			return on + ".b";
		if (type == "Date" && name == "toString")
			return "$str(" + on + ")";
		if (host.hostClass(type) == null || type == "Dynamic") {
			// Nothing says what it is: a string or an array answers to Haxe's names, not to js's own
			if (byName(name))
				return "$dyn(" + on + ", " + quote(name) + ", [" + args(kids, 0) + "])";
		} else
			onHost(type, name);
		return hostResult(on + dot(name) + "(" + args(kids, 0, restAt(type, name)) + ")", n);
	}

	// Haxe methods of String and Array whose js namesake is missing or answers a null argument otherwise
	static final NATIVE = [
		"substr", "substring", "charCodeAt", "cca", "lastIndexOf", "indexOf", "slice", "insert", "remove", "copy", "iterator", "keyValueIterator",
		"contains", "resize", "join", "map", "filter", "toString", "sort", "concat"
	];

	// Names that js has on every object or function and C++ does not. Read from a value nobody knows the type of,
	// they are asked for with care
	static final OF_JS = [
		"constructor", "valueOf", "hasOwnProperty", "isPrototypeOf", "propertyIsEnumerable", "toLocaleString", "toString", "__proto__", "call", "apply", "bind", "prototype"
	];

	function isUnknown(type:String):Bool
		return !classIds.exists(type) && (type == "Dynamic" || host.hostClass(type) == null);

	static function isNull(kids:Array<OpNode>, i:Int):Bool
		return i >= kids.length || kids[i].op == "NULL";

	function onString(on:String, name:String, kids:Array<OpNode>):String {
		inline function arg(i:Int):String
			return expr(kids[i]);
		return switch (name) {
			case "charCodeAt": "$cca(" + on + ", " + arg(0) + ")";
			case "cca": "(" + on + ".charCodeAt(" + arg(0) + ") | 0)";
			case "toString": on;
			case "substr" if (isNull(kids, 1)): on + ".substr(" + arg(0) + ")";
			case "substr": "$substr(" + on + ", " + arg(0) + ", " + arg(1) + ")";
			case "substring" if (isNull(kids, 1)): on + ".substring(" + arg(0) + ")";
			case "substring" if (kids[1].kind == KObj): "$substring(" + on + ", " + arg(0) + ", " + arg(1) + ")";
			case "indexOf" if (isNull(kids, 1)): on + ".indexOf(" + arg(0) + ")";
			case "lastIndexOf" if (isNull(kids, 1)): on + ".lastIndexOf(" + arg(0) + ")";
			case "lastIndexOf": "$dyn(" + on + ", \"lastIndexOf\", [" + arg(0) + ", " + arg(1) + "])";
			case "charAt", "substring", "indexOf", "split", "toUpperCase", "toLowerCase": on + "." + name + "(" + args(kids, 0) + ")";
			case _:
				lost("String." + name);
				on + dot(name) + "(" + args(kids, 0) + ")";
		};
	}

	function onArray(on:String, name:String, kids:Array<OpNode>, k:Kind):String {
		inline function arg(i:Int):String
			return expr(kids[i]);
		inline function value(i:Int):String
			return k == KObj ? expr(kids[i]) : as(kids[i], k);
		return switch (name) {
			case "push", "unshift": on + "." + name + "(" + value(0) + ")";
			case "pop", "shift", "reverse", "concat", "splice", "sort": on + "." + name + "(" + args(kids, 0) + ")";
			case "copy": on + ".slice()";
			case "slice" if (isNull(kids, 1)): on + ".slice(" + arg(0) + ")";
			case "indexOf" if (isNull(kids, 1)): on + ".indexOf(" + arg(0) + ")";
			case "lastIndexOf" if (isNull(kids, 1)): on + ".lastIndexOf(" + arg(0) + ")";
			case "contains": on + ".includes(" + arg(0) + ")";
			case "insert": on + ".splice(" + arg(0) + ", 0, " + value(1) + ")";
			case "remove": "$remove(" + on + ", " + arg(0) + ")";
			case "join": "$join(" + on + ", " + arg(0) + ")";
			case "resize", "__SetSize", "__SetSizeExact": "$resize(" + on + ", " + arg(0) + ", " + zero(k) + ")";
			case "__get", "__unsafe_get": item(on + "[" + arg(0) + "]", k);
			case "__set", "__unsafe_set": "(" + on + "[" + arg(0) + "] = " + value(1) + ")";
			case "toString": "$str(" + on + ")";
			case _: "$dyn(" + on + ", " + quote(name) + ", [" + args(kids, 0) + "])";
		};
	}

	static final PRELUDE = "
const $own = Object.prototype.hasOwnProperty;
const $estr = $host.enumText;
function $def(c, n, v){ Object.defineProperty(c, n, {value: v, writable: true, enumerable: true, configurable: true}); }
function $props(o, p){ o.__properties__ = Object.assign({}, o.__properties__, p); }
function $isInt(v){ return typeof v === \"number\" && (v | 0) === v; }
function $isEnum(v, t){ return v != null && v.__enum__ === t; }
const $R = $host.hostClass(\"Reflect\"), $bind = $R.bind, $native = $R.native, $field = $R.field, $listed = $host.listed, $class = $host.hostClass(\"Type\").getClass;
function $bound(o, v, n){ return typeof o === \"string\" || Array.isArray(o) ? $native(o, n) : $own.call(o, n) ? v : $bind(o, v); }
function $member(o, v, n){ return typeof v !== \"function\" ? v : $bound(o, v, n); }
function $name(o){ return typeof o === \"function\" ? $field(o, \"name\") : $member(o, o.name, \"name\"); }
function $set(o, n, v){ $R.setField($some(o), n, v); return v; }
function $some(o){ if (o == null) throw \"Null Object Reference\"; return o; }
function $param(e, i){ return $host.enumParam(e, i); }
function $cast(v, c){ return typeof c === \"function\" && v instanceof c ? v : $host.checkCast(v, c); }
function $raw(e){ return $host.raw(e); }
function $cca(s, i){ const c = s.charCodeAt(i); return c === c ? c : null; }
function $substr(s, p, l){
	if (l == null) return s.substr(p);
	if (p < 0) p = Math.max(0, p + s.length);
	return s.substr(p, l < 0 ? s.length + l - p : l);
}
function $substring(s, a, b){ return b == null ? s.substring(a) : s.substring(a, b); }
function $remove(a, v){ const i = a.indexOf(v); if (i < 0) return false; a.splice(i, 1); return true; }
function $resize(a, n, z){ let i = a.length; if (n < i) a.length = n; else for (; i < n; i++) a.push(z); }
function $put(a, i, v, z){ if (i > a.length) $resize(a, i, z); return a[i] = v; }
function $join(a, s){
	for (let i = 0; i < a.length; i++) {
		const t = typeof a[i];
		if (t !== \"string\" && (t !== \"number\" || (a[i] | 0) !== a[i])) { const l = []; for (let k = 0; k < a.length; k++) l.push($str(a[k])); return l.join(s); }
	}
	return a.join(s);
}
function $dyn(o, n, p){
	if (typeof o === \"string\") switch (n) {
		case \"substr\": return $substr(o, p[0], p[1]);
		case \"substring\": return $substring(o, p[0], p[1]);
		case \"charCodeAt\": return $cca(o, p[0]);
		case \"cca\": return o.charCodeAt(p[0]) | 0;
		case \"lastIndexOf\": return p[1] == null ? o.lastIndexOf(p[0]) : o.lastIndexOf(p[0], p[1]);
		case \"iterator\": return $host.stringIterator(o);
		case \"keyValueIterator\": return $host.stringPairs(o);
		case \"charAt\": case \"indexOf\": case \"split\": case \"toLowerCase\": case \"toUpperCase\": case \"toString\": return o[n](...p);
	}
	else if (Array.isArray(o)) switch (n) {
		case \"lastIndexOf\": return p[1] == null ? o.lastIndexOf(p[0]) : o.lastIndexOf(p[0], p[1]);
		case \"slice\": return p[1] == null ? o.slice(p[0]) : o.slice(p[0], p[1]);
		case \"insert\": o.splice(p[0], 0, p[1]); return null;
		case \"remove\": return $remove(o, p[0]);
		case \"copy\": return o.slice();
		case \"contains\": return o.includes(p[0]);
		case \"resize\": $resize(o, p[0], null); return null;
		case \"join\": return $join(o, p[0]);
		case \"toString\": return $str(o);
		case \"map\": { const r = []; for (let i = 0; i < o.length; i++) r.push(p[0](o[i])); return r; }
		case \"filter\": { const r = []; for (let i = 0; i < o.length; i++) if (p[0](o[i])) r.push(o[i]); return r; }
		case \"iterator\": return $host.arrayIterator(o);
		case \"keyValueIterator\": return $host.arrayPairs(o);
		case \"concat\": case \"indexOf\": case \"pop\": case \"push\": case \"reverse\": case \"shift\": case \"sort\": case \"splice\": case \"unshift\": return o[n](...p);
	}
	else if (n === \"toString\") return $str(o);
	if (o == null) throw \"Null Object Reference\";
	const f = $field(o, n);
	if (f == null) throw \"Null Function\";
	return f.apply(o, p);
}
$R.call = $dyn;
function $parseInt(s){ const v = parseInt(s); return v !== v ? null : v > 2147483647 && !/^\\s*[-+]?0x/i.test(s) ? 2147483647 : v < -2147483648 ? -2147483648 : v | 0; }
";
}
