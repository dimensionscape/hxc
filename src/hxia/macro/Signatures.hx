package hxia.macro;

#if macro
import haxe.macro.Context;
import haxe.macro.Type;
#end

// Writes down, in the host's build, which of its classes' fields and results are an Int, a Float, a
// Bool or a String, as the resource "hxia.signatures" that HostSignatures reads. A script does not
// carry the types of the host's members, and js cannot tell them from the values.
//   --macro hxia.macro.Signatures.embed()
class Signatures {
	#if macro
	public static function embed():Void {
		Context.onGenerate(function(types) {
			var out = new StringBuf(), rest = new StringBuf();
			for (t in types)
				switch (t) {
					case TInst(_.get() => c, _):
						switch (c.kind) {
							case KTypeParameter(_) | KExpr(_): continue;
							case _:
						}
						// The ninth is the other fields, by which a missing one is found. A class's methods are in
						// js itself, an interface's are not: those are here too, or all with -D hxia-every-name
						var by = [for (_ in 0...9) []];
						for (f in c.fields.get())
							note(f, by, c.isInterface || Context.defined("hxia-every-name"), "");
						for (f in c.statics.get())
							note(f, by, c.isInterface || Context.defined("hxia-every-name"), "!");
						if (!c.isExtern) {
							if (c.constructor != null)
								noteRest(c, c.constructor.get(), "", rest);
							for (f in c.fields.get())
								noteRest(c, f, "", rest);
							for (f in c.statics.get())
								noteRest(c, f, "!", rest);
						}
						var sup = c.superClass != null ? path(c.superClass.t.get()) : c.isInterface ? [for (i in c.interfaces) path(i.t.get())].join(",") : "";
						out.add(path(c) + ";" + sup + ";" + [for (l in by) l.join(",")].join(";") + "\n");
					case _:
				}
			Context.addResource("hxia.signatures", haxe.io.Bytes.ofString(out.toString()));
			Context.addResource("hxia.rest", haxe.io.Bytes.ofString(rest.toString()));
		});
	}

	// A static is marked with a "!", a property that holds nothing by itself with a "~"
	static function note(f:ClassField, by:Array<Array<String>>, methods:Bool, mark:String):Void {
		switch (f.kind) {
			case FVar(read, write):
				var k = kind(f.type);
				if (mark == "" && read.match(AccCall | AccNever) && write.match(AccCall | AccNever) && !f.meta.has(":isVar"))
					mark = "~";
				by[k > 0 ? k - 1 : 8].push(mark + f.name);
			case FMethod(_):
				switch (Context.follow(f.type)) {
					case TFun(_, ret):
						var k = kind(ret);
						if (k > 0 || methods)
							by[k > 0 ? k + 3 : 8].push(f.name);
					case _:
				}
		}
	}

	// A function that takes any number of arguments, with how many it has before those: "class;! for a static;name;count"
	static function noteRest(c:ClassType, f:ClassField, mark:String, out:StringBuf):Void {
		if (!f.kind.match(FMethod(MethNormal | MethDynamic)))
			return;
		switch (Context.follow(f.type)) {
			case TFun(args, _) if (args.length > 0):
				switch (Context.follow(args[args.length - 1].t)) {
					case TAbstract(_.get() => a, _) if (a.name == "Rest" && a.pack.join(".") == "haxe"):
						out.add(path(c) + ";" + mark + ";" + f.name + ";" + (args.length - 1) + "\n");
					case _:
				}
			case _:
		}
	}

	// 1 Int, 2 Float, 3 Bool, 4 String, 0 anything else, a Null<Int> among them
	static function kind(t:Type):Int {
		return switch (t) {
			case TAbstract(_.get() => a, params):
				switch (a.pack.concat([a.name]).join(".")) {
					case "Int" | "UInt": 1;
					case "Float" | "Single": 2;
					case "Bool": 3;
					case "Null" | "Void" | "Dynamic" | "Any": 0;
					case _: a.meta.has(":coreType") ? 0 : kind(haxe.macro.TypeTools.applyTypeParameters(a.type, a.params, params));
				}
			case TInst(_.get() => c, _): c.name == "String" && c.pack.length == 0 ? 4 : 0;
			case TType(_, _): kind(Context.follow(t, true));
			case TLazy(f): kind(f());
			case TMono(r) if (r.get() != null): kind(r.get());
			case _: 0;
		};
	}

	static function path(c:ClassType):String {
		for (m in c.meta.extract(":native"))
			if (!c.isExtern && m.params.length == 1)
				switch (m.params[0].expr) {
					case EConst(CString(s, _)): return s;
					case _:
				}
		return c.pack.concat([c.name]).join(".");
	}
	#end
}
