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
			var out = new StringBuf();
			for (t in types)
				switch (t) {
					case TInst(_.get() => c, _):
						switch (c.kind) {
							case KTypeParameter(_) | KExpr(_): continue;
							case _:
						}
						var by = [for (_ in 0...8) []];
						for (f in c.fields.get().concat(c.statics.get()))
							note(f, by);
						var sup = c.superClass == null ? "" : path(c.superClass.t.get());
						out.add(path(c) + ";" + sup + ";" + [for (l in by) l.join(",")].join(";") + "\n");
					case _:
				}
			Context.addResource("hxia.signatures", haxe.io.Bytes.ofString(out.toString()));
		});
	}

	static function note(f:ClassField, by:Array<Array<String>>):Void {
		switch (f.kind) {
			case FVar(_, _):
				var k = kind(f.type);
				if (k > 0)
					by[k - 1].push(f.name);
			case FMethod(_):
				switch (Context.follow(f.type)) {
					case TFun(_, ret):
						var k = kind(ret);
						if (k > 0)
							by[k + 3].push(f.name);
					case _:
				}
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
