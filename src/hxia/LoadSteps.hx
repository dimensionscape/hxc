package hxia;

#if js
import hxia.cppia.Decoder;
import hxia.cppia.Loader;
import hxia.cppia.ModuleIR;
import hxia.cppia.OpTree;
import hxia.lower.DirectWorld;
import hxia.lower.JsDirect;

// Loads the application's own script (HostBuilder.direct) a class at a time, so a page can draw and
// say how far it is in between. It does what Runtime.load does, in the same order.
@:access(hxia.Runtime)
@:access(hxia.cppia.Decoder)
@:access(hxia.lower.JsDirect)
class LoadSteps {
	// From 0 to 1. Reading the classes is about a third of the work and writing them half
	public var done(default, null):Float = 0;
	public var module(default, null):Null<Module>;

	final runtime:Runtime;
	final ir:ModuleIR;
	final decoder:Decoder;
	final tree = new ModuleTree();
	final world = new DirectWorld();
	var writer:Null<JsDirect>;
	var written = 0;
	var manifest:Manifest;
	var name:String;

	public function new(runtime:Runtime, bytes:haxe.io.Bytes, ?id:String) {
		if (runtime.disposed)
			throw new hxia.Errors.LoadError("runtime disposed");
		if (!runtime.host.isDirect)
			throw new hxia.Errors.LoadError("LoadSteps is for the application's own script, by a host built with direct()");
		this.runtime = runtime;
		name = id;
		ir = Loader.parse(bytes);
		decoder = Decoder.of(ir);
	}

	// What a step has thrown, and every later one throws again: a script that was refused stays so
	var failed:Null<haxe.Exception> = null;

	// Does one step. False once the module is there
	public function next():Bool {
		if (failed != null)
			throw failed;
		return try step() catch (e:haxe.Exception) {
			failed = e;
			throw e;
		}
	}

	function step():Bool {
		if (module != null)
			return false;
		if (tree.decls.length < ir.classCount) {
			tree.decls.push(decoder.decl());
			done = 0.3 * tree.decls.length / ir.classCount;
		} else if (manifest == null) {
			decoder.rest(tree);
			manifest = Runtime.readManifest(tree, [for (b in ir.strings) b.getString(0, b.length)]);
			name = runtime.admit(manifest, name);
		} else if (writer == null) {
			writer = new JsDirect(ir, tree, world);
			writer.begin();
			done = 0.45;
		} else if (written < writer.sorted.length) {
			writer.fields(writer.sorted[written]);
			writer.classDecl(writer.sorted[written++]);
			done = 0.45 + 0.45 * written / writer.sorted.length;
		} else {
			writer.fieldsIn(tree.main);
			module = runtime.add(name, runtime.linkDirect(name, manifest, ir, tree, world, {source: writer.finish(), missing: writer.missing}));
			done = 1;
		}
		return module == null;
	}
}
#end
