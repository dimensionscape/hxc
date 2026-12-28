#if macro
import haxe.macro.Context;
import sys.io.File;

using StringTools;

// Prints what the generated C++ of each class gives to scripts: the functions its table lists, with their
// signatures; the wrappers it writes that the table does not list; and the methods it lets a script
// override, each with the slot of the script's vtable it looks in.
class Glue {
	static function print(classes:String) {
		Context.onAfterGenerate(function() {
			for (name in classes.split(",")) {
				var cpp = File.getContent('out/src/$name.cpp').replace("\r\n", "\n");
				var table = all(~/ScriptNamedFunction\("(\w+)",\w+,"(\w*)"/, cpp);
				var listed = [for (f in table) "__s_" + f.split(" ")[0]];
				var wrappers = all(~/static void CPPIA_CALL (__s_\w+)()\(/, cpp).filter(f -> listed.indexOf(f) < 0);
				var overrides = all(~/(\w+)\( [^\n]*\) \{\n\tif \(__scriptVTable\[(\d+)\]/, cpp);
				var calls = all(~/(\w+)()\( [^\n]*\) \{\n\t\t::hx::CppiaCtx/, cpp);
				Sys.println(name + ": " + table.join(", "));
				if (wrappers.length > 0) Sys.println("  not listed: " + wrappers.join(", "));
				if (overrides.length + calls.length > 0) Sys.println("  overrides: " + overrides.concat(calls).join(", "));
				for (f in all(~/Throw\(HX_\("([^"]*)()"/, cpp)) Sys.println("  throws: " + f);
			}
		});
	}

	// Every match's first group, and its second after a space.
	static function all(r:EReg, s:String):Array<String> {
		var found = [];
		while (r.match(s)) {
			found.push(r.matched(1) + (r.matched(2) == "" ? "" : " " + r.matched(2)));
			s = r.matchedRight();
		}
		return found;
	}
}
#end
