package hxc.context;

import hxc.ast.Position;
import hxc.ast.Ast;
import hxc.core.Type;
import hxc.core.TypeFunctions;
import hxc.core.TypingError;
import hxc.context.Context;
import hxc.core.Globals.Path;
import hxc.core.Globals.Platform;
import haxe.ds.StringMap;
import sys.FileSystem;

class ModuleLoader {
	public static function attach(ctx:Context):Void {
		// Resolve a @:multiType abstract's concrete specialization through the typer first.
		hxc.core.TypeFunctions.multiTypeResolver = function(a,
				pl) return try hxc.typing.Typer.resolveMultiTypeConcrete(a, pl, Position.nullPos) catch (_:Dynamic) null;
		ctx.getType = function(path:Path, p:Position, ?sub:String):ModuleType {
			// An empty package and type name marks cursor type completion; answer before rejecting empty
			// module names.
			if (path.pack.length == 0 && path.name == "" && sub == null && hxc.parser.Parser.displayFile != null)
				hxc.typing.TypeResolve.answerTypeHintCompletion(ctx, p);
			if (path.name == "")
				throw new ContextError("Empty module name is not allowed", p);
			return loadTypeDef(ctx, path, p, sub);
		};
		ctx.defineType = function(mt:ModuleType):Void {
			var m = TypeFunctions.tModule(mt);
			addModule(ctx, m);
		};
	}

	public static function isAbsolutePath(f:String):Bool {
		if (f.length == 0)
			return false;
		var c = f.charCodeAt(0);
		if (c == "/".code)
			return true;
		if ((c >= "A".code && c <= "Z".code) || (c >= "a".code && c <= "z".code))
			return hxc.core.Globals.isWindows && f.length > 1 && f.charCodeAt(1) == ":".code;
		if (c == 92)
			return hxc.core.Globals.isWindows;
		return false;
	}

	// Cache hits and misses, listing each class-path directory once with the empty class path last.
	// Return absolute names unchecked so opening them reports failures.
	public static function findFile(ctx:Context, relPath:String, m:Path, p:Position):String {
		var file = findFileOpt(ctx, relPath);
		if (file == null)
			throw new ContextError("Type not found : " + Context.sTypePath(m), p, ModuleNotFound(m));
		return file;
	}

	public static function findFileOpt(ctx:Context, f:String):Null<String> {
		if (ctx.fileLookupCache.exists(f))
			return ctx.fileLookupCache.get(f);
		if (isAbsolutePath(f)) {
			ctx.fileLookupCache.set(f, f);
			return f;
		}
		var fDir = filenameDirname(f);
		var found:Null<String> = null;
		var paths = ctx.classPath;
		var i = 0;
		var hadEmpty = false;
		while (true) {
			if (i >= paths.length) {
				if (hadEmpty)
					break;
				paths = [""];
				i = 0;
				hadEmpty = true;
				continue;
			}
			var cp = paths[i++];
			var dir = filenameDirname(cp + f);
			// A previously cached directory would already have recorded this file.
			if (!ctx.readdirCache.exists(cp + "\n" + dir)) {
				cacheDirectory(ctx, cp, dir, fDir);
				var hit = ctx.fileLookupCache.get(f);
				if (hit != null) {
					found = hit;
					break;
				}
			}
			if (cp == "")
				hadEmpty = true;
		}
		ctx.fileLookupCache.set(f, found);
		return found;
	}

	// Platform-suffixed files override plain names, using .macro in the macro world. Ignore suffixes
	// while loading core API types.
	static function cacheDirectory(ctx:Context, cp:String, dir:String, fDir:String):Void {
		var platformExt = "." + (ctx.defines.rawDefined("macro") ? "macro" : hxc.core.Globals.platformName(ctx.platform));
		var isLoadingCoreApi = ctx.defines.rawDefined("core_api");
		// The .NET runtime's root lists the files embedded in hxc instead of a directory.
		var listing:Null<Array<String>> = if (hxc.codegen.dotnet.RuntimeSources.isVirtual(cp)) hxc.codegen.dotnet.RuntimeSources.readDirectory(dir) else
			hxc.core.HostFile.readDirectoryOpt(dir);
		ctx.readdirCache.set(cp + "\n" + dir, listing);
		if (listing == null)
			return;
		var seenInDir = new haxe.ds.StringMap<Bool>();
		for (fileOwnName in listing) {
			var relativeToClasspath = fDir == "." ? fileOwnName : fDir + "/" + fileOwnName;
			if (skipEvalOverlayFile(ctx, cp, relativeToClasspath))
				continue;
			var isPlatformSpecific = false;
			var representation = relativeToClasspath;
			if (!isLoadingCoreApi) {
				var ext = filenameExtension(relativeToClasspath);
				if (platformExt == filenameExtension(removeExtension(relativeToClasspath))) {
					isPlatformSpecific = true;
					representation = removeExtension(removeExtension(relativeToClasspath)) + ext;
				}
			}
			var alreadyCached = ctx.fileLookupCache.exists(representation);
			if (!alreadyCached || (isPlatformSpecific && seenInDir.exists(representation))) {
				var path = dir == "." ? fileOwnName : dir + "/" + fileOwnName;
				ctx.fileLookupCache.set(representation, path);
				seenInDir.set(representation, true);
				// a source file this directory answers for is likely to be read soon
				if (StringTools.endsWith(fileOwnName, ".hx"))
					hxc.core.ReadAhead.offer(path);
			}
		}
	}

	static function filenameExtension(file:String):String {
		var dot = file.lastIndexOf(".");
		return dot < 0 ? file : file.substr(dot);
	}

	static function removeExtension(file:String):String {
		var dot = file.lastIndexOf(".");
		return dot < 0 ? file : file.substr(0, dot);
	}

	// Win32 dirname accepts slash, backslash and colon separators while preserving a drive prefix.
	static function filenameDirname(name:String):String {
		var drive = "";
		var path = name;
		if (hxc.core.Globals.isWindows && name.length >= 2 && name.charCodeAt(1) == ":".code) {
			var c = name.charCodeAt(0);
			if ((c >= "A".code && c <= "Z".code) || (c >= "a".code && c <= "z".code)) {
				drive = name.substr(0, 2);
				path = name.substr(2);
			}
		}
		if (path == "")
			return drive + ".";
		var n = path.length - 1;
		while (n >= 0 && isDirSep(path.charCodeAt(n)))
			n--;
		if (n < 0)
			return drive + path.substr(0, 1);
		while (n >= 0 && !isDirSep(path.charCodeAt(n)))
			n--;
		if (n < 0)
			return drive + ".";
		while (n >= 0 && isDirSep(path.charCodeAt(n)))
			n--;
		return drive + (n < 0 ? path.substr(0, 1) : path.substr(0, n + 1));
	}

	static inline function isDirSep(c:Int):Bool {
		return c == "/".code || (hxc.core.Globals.isWindows && (c == 92 || c == ":".code));
	}

	// On emscripten, use generic EventLoop, Condition and Semaphore because the eval overlay requires
	// unavailable libuv.
	static function skipEvalOverlayFile(ctx:Context, dir:String, relPath:String):Bool {
		#if !emscripten
		return false;
		#end
		if (ctx.platform != Platform.Eval)
			return false;
		var d = StringTools.replace(dir, "\\", "/");
		if (!StringTools.endsWith(d, "/"))
			d += "/";
		if (!StringTools.endsWith(d, "/eval/_std/"))
			return false;
		return relPath == "sys/thread/EventLoop.hx" || relPath == "sys/thread/Condition.hx" || relPath == "sys/thread/Semaphore.hx";
	}

	// Read display-stdin once and register its contents for diagnostics as well as parsing.
	static var stdinConsumed = false;
	static var stdinContent:Null<String> = null;

	// Server display source follows a request's 0x01 byte. Prefer it over stdin so parsing cannot
	// consume the next frame header.
	public static var currentStdin:Null<String> = null;

	public static function resetPerRequest():Void {
		stdinConsumed = false;
		stdinContent = null;
	}

	public static function parseModuleFile(ctx:Context, src:String, file:String, runPdi:Bool = true):Package {
		var pkg = hxc.parser.Parser.parseModuleString(src, file, ctx.defines);
		// A comment holding the cursor answers the request from the lexer, so the display file yields no
		// module and nothing is typed after it. hxc lexes the whole file first, so the answer is raised
		// once the parse is done.
		if (hxc.parser.Parser.commentAnswered && hxc.parser.Parser.matchesDisplayFile(file))
			throw new hxc.compiler.DisplayXml.DisplayRaised();
		ctx.log("Parsed " + file);
		if (runPdi)
			hxc.parser.Parser.runPendingPdi();
		return pkg;
	}

	public static function moduleFileContent(ctx:Context, file:String):String {
		// A file of the .NET runtime embedded in hxc, registered so diagnostics can quote it.
		if (hxc.codegen.dotnet.RuntimeSources.isVirtual(file)) {
			var content = hxc.codegen.dotnet.RuntimeSources.content(file);
			if (content == null)
				throw "no embedded file " + file;
			return Position.registerFileContent(file, content);
		}
		if (ctx.fileContents.length > 0) {
			for (fc in ctx.fileContents) {
				if (fc.contents == null)
					continue;
				if (hxc.core.PathKey.same(fc.file, file)) {
					// Resolve reported positions against the request's supplied contents and file name, rather
					// than the disk copy.
					if (fc.file != file)
						Position.registerFileContent(fc.file, fc.contents);
					return Position.registerFileContent(file, fc.contents);
				}
			}
		}
		var df = hxc.parser.Parser.displayFile;
		if (df != null && ctx.defines.rawDefined("display_stdin")) {
			if (hxc.core.PathKey.same(file, df)) {
				if (!stdinConsumed) {
					stdinConsumed = true;
					stdinContent = currentStdin != null ? currentStdin : (try Sys.stdin().readAll().toString() catch (_:Dynamic) null);
				}
				if (stdinContent != null)
					return Position.registerFileContent(file, stdinContent);
			}
		}
		return Position.getFileContent(file);
	}

	// The file a module path resolves to, remembered per module in moduleToFile. It composes pack/Name.hx
	// and asks findFile once; the directory caching behind findFile is what answers with a
	// platform-suffixed file instead. A remapped first package segment composes the remap's directory,
	// leaving the module path itself unchanged.
	public static function resolveModuleFile(ctx:Context, m:Path, p:Position):String {
		var key = m.pack.length == 0 ? m.name : m.pack.join(".") + "." + m.name;
		var cached = ctx.moduleToFile.get(key);
		if (cached != null)
			return cached;
		var rm = ctx.remapPath(m);
		var prefix = rm.pack.length == 0 ? rm.name : rm.pack.join("/") + "/" + rm.name;
		var file = findFile(ctx, prefix + ".hx", m, p);
		// a std.xxxx path that lands on a real std file is not that file's package, so it does not resolve
		// here at all and the caller retries without the prefix.
		if (m.pack.length > 0 && m.pack[0] == "std") {
			var norm = StringTools.replace(file, "\\", "/").toLowerCase();
			for (sp in ctx.stdPath) {
				var n = StringTools.replace(sp, "\\", "/").toLowerCase();
				if (n != "" && StringTools.startsWith(norm, n))
					throw new ContextError("Module not found : " + Context.sTypePath(m), p);
			}
		}
		ctx.moduleToFile.set(key, file);
		return file;
	}

	static function makeModule(ctx:Context, mpath:Path, file:String):ModuleDef {
		// Store full native path, signature and mtime for server/module reporting.
		var full = hxc.core.PathKey.fullPath(file);
		var time = hxc.core.FileTime.fileTime(full);
		return {
			id: TypeFunctions.allocMid(),
			path: mpath,
			types: [],
			statics: null,
			extra: TypeFunctions.moduleExtra(full, ctx.defines.getSignature(), time, ctx.isMacro ? MMacro : MCode, getPolicy(ctx, mpath))
		};
	}

	// Accumulate matching module policies in reverse registration order.
	public static function getPolicy(ctx:Context, mpath:Path):Array<hxc.core.Type.ModuleCheckPolicy> {
		if (ctx.moduleCheckPolicies.length == 0)
			return [];
		var sl1 = hxc.ast.Ast.fullDotPath2(mpath, mpath);
		var acc:Array<hxc.core.Type.ModuleCheckPolicy> = [];
		for (e in ctx.moduleCheckPolicies)
			if (hxc.ast.Ast.matchPath(e.recursive, sl1, e.filter))
				acc = e.policy.concat(acc);
		return acc;
	}

	static function applyTypePatches(ctx:Context, path:Path, meta:Metadata, ?fields:Array<ClassField>):{meta:Metadata, fields:Array<ClassField>} {
		if (ctx.typePatches.length == 0)
			return {meta: meta, fields: fields};
		function samePath(a:Path, b:Path):Bool
			return a.name == b.name && sameArray(a.pack, b.pack);
		var classMeta = meta;
		var result = fields;
		for (patch in ctx.typePatches) {
			if (!samePath(path, patch.path))
				continue;
			if (patch.field == null) {
				classMeta = classMeta.concat(patch.meta);
				continue;
			}
			if (result == null)
				continue;
			var next:Array<ClassField> = [];
			for (field in result) {
				var isStatic = false;
				for (access in field.cffAccess)
					if (access.access == AStatic)
						isStatic = true;
				if (field.cffName.name != patch.field || isStatic != patch.isStatic) {
					next.push(field);
					continue;
				}
				// A patched field is a new field: the parsed one may be the server's cached declaration,
				// which must
				// stay unchanged.
				var kind = field.cffKind;
				if (patch.typeHint != null)
					switch (kind) {
						case FVar(_, e):
							kind = FVar(patch.typeHint, e);
						case FProp(get, set, _, e):
							kind = FProp(get, set, patch.typeHint, e);
						case FFun(f):
							kind = FFun({
								fParams: f.fParams,
								fArgs: f.fArgs,
								fType: patch.typeHint,
								fExpr: f.fExpr
							});
					}
				if (!patch.remove) {
					var patched = new ClassField(field.cffName, field.cffDoc, field.cffPos, field.cffMeta.concat(patch.meta), field.cffAccess, kind);
					patched.cffNameOrigin = Ast.fieldNameOrigin(field);
					next.push(patched);
				}
			}
			result = next;
		}
		return {meta: classMeta, fields: result};
	}

	// Haxe 4.3.7 applies a class's type patches when the class builds (patch_class, after set_heritance),
	// not when its module loads. hxc applies them at the load, so a class made before a patch was registered
	// (StringTools, which the core types load ahead of the init macros) gets the patch's class metadata here,
	// at the start of its build, before heritage resolution: an approximation of Haxe's timing that still
	// comes before its @:build entries are read. A field patch still only reaches a class made after it: the
	// field shells are registered at the load.
	public static function applyLateClassPatches(ctx:Context, c:TClass):Void {
		var mark = ctx.classPatchMarks.get(c);
		if (mark == null || mark.seen >= ctx.typePatches.length)
			return;
		var added:Metadata = [];
		for (i in mark.seen...ctx.typePatches.length) {
			var patch = ctx.typePatches[i];
			if (patch.field == null && patch.path.name == mark.path.name && sameArray(patch.path.pack, mark.path.pack))
				added = added.concat(patch.meta);
		}
		mark.seen = ctx.typePatches.length;
		if (added.length == 0)
			return;
		c.meta = c.meta.concat(added);
		// The declaration is replaced, not written into: it may be the server's cached copy.
		var key = Context.pathKey(c.path);
		var entry = ctx.declGet(key, "ModuleLoader.applyLateClassPatches");
		if (entry != null)
			switch (entry.decl) {
				case EClass(d):
					ctx.declSet(key, {
						decl: EClass({
							dName: d.dName,
							dDoc: d.dDoc,
							dParams: d.dParams,
							dMeta: d.dMeta.concat(added),
							dFlags: d.dFlags,
							dData: d.dData
						}),
						pos: entry.pos
					});
				case _:
			}
	}

	// Restore cached module imports without replacing existing types; import-only declarations append
	// no types.
	public static function typeImportsIntoModule(ctx:Context, m:ModuleDef, imports:Array<TypeDecl>):Void {
		createModuleTypes(ctx, m, handleImportHx(ctx, m, imports), true);
	}

	// Hold type-parameter display answers until typeModule finishes creating the module's types.
	public static var creatingModuleTypes:Int = 0;
	public static var typeParamDisplay:Null<{
		t:T,
		p:Position,
		scope:TypeParams,
		owner:Path
	}> = null;

	static function createModuleTypes(ctx:Context, m:ModuleDef, tdecls:Array<TypeDecl>, keepTypes:Bool = false, queueBuilds:Bool = true,
			deferGlobalMeta:Bool = false):Void {
		creatingModuleTypes++;
		try
			createModuleTypes_(ctx, m, tdecls, keepTypes, queueBuilds, deferGlobalMeta)
		catch (e:Dynamic) {
			creatingModuleTypes--;
			throw e;
		}
		creatingModuleTypes--;
	}

	// Leading lowercase identifiers form the package; the first other segment is the module, followed
	// by an optional subtype and static. Empty or package-wildcard paths return null; fieldAt
	// identifies the static segment.
	static function splitImportPath(parts:Array<String>):{
		modulePath:Path,
		sub:Null<String>,
		field:Null<String>,
		fieldAt:Int
	} {
		var pack:Array<String> = [];
		var i = 0;
		while (i < parts.length) {
			if (!hxc.ast.Ast.isLowerIdent(parts[i]))
				break;
			pack.push(parts[i]);
			i++;
		}
		if (i >= parts.length)
			return null;
		var moduleName = parts[i];
		i++;
		var sub:Null<String> = null;
		var field:Null<String> = null;
		if (i < parts.length) {
			// Lowercase segments name statics. Other segments first try a subtype, then fall back to
			// statics; after a subtype, any case may name a static or enum constructor.
			if (!hxc.ast.Ast.isLowerIdent(parts[i])) {
				sub = parts[i];
				i++;
				if (i < parts.length)
					field = parts[i];
			} else {
				field = parts[i];
			}
		}
		return {
			modulePath: {pack: pack, name: moduleName},
			sub: sub,
			field: field,
			fieldAt: i
		};
	}

	public static function bindImport(ctx:Context, m:ModuleDef, imports:hxc.context.Context.ModuleImports, imp:Import, declPos:Position, impIdx:Int,
			contextInitAdd:(Void->Void)->Void):Void {
		var parts = [for (pn in imp.path) pn.name];
		// Defer static imports until the owning class builds, preserving declaration-order diagnostics.
		// Failed import initialization never queues this lookup.
		function deferStaticImport(split:{
			modulePath:Path,
			sub:Null<String>,
			field:Null<String>,
			fieldAt:Int
		}, p:Position):Void {
			if (split.sub == null && split.field == null)
				return;
			var mpath = split.modulePath, sub = split.sub, field = split.field;
			var pField = field != null && split.fieldAt < imp.path.length ? imp.path[split.fieldAt].pos : p;
			contextInitAdd(function() {
				if (impIdx >= 0 && imports.importFailed(p))
					return;
				var md = try loadImportedModule(ctx, mpath, p) catch (_:Dynamic) return;
				function build(c:TClass):Void {
					try {
						hxc.typing.TypeResolve.resolveModule(ctx, c.module);
						hxc.typing.TypeResolve.forceQueuedBuild(c);
					} catch (e:Dynamic)
						hxc.core.TypingError.FatalError.pass(e);
				}
				// Build class or abstract implementations before looking up statics; enums offer constructors.
				function addStaticInit(mt:ModuleType, s:String):Bool {
					return switch (TypeFunctions.resolveTypedef(mt)) {
						case TClassDecl(c):
							build(c);
							c.statics.exists(s);
						case TAbstractDecl(a) if (a.impl != null):
							build(a.impl);
							a.impl.statics.exists(s);
						case TEnumDecl(e):
							try
								hxc.typing.TypeResolve.resolveModule(ctx, e.module)
							catch (ex:Dynamic)
								hxc.core.TypingError.FatalError.pass(ex);
							e.constrs.exists(s);
						case _: false;
					};
				}
				if (sub != null && field != null) {
					var tsub = hxc.filters.ImportCheck.namedType(md, sub);
					if (tsub != null && !addStaticInit(tsub, field))
						ctx.addDiagnostic(Context.sTypePath(TypeFunctions.tPath(tsub)) + " has no field " + field, Position.union(p, pField));
					return;
				}
				var tsub = field != null ? field : sub;
				if (hxc.filters.ImportCheck.namedType(md, tsub) != null)
					return;
				if (md.statics != null) {
					build(md.statics);
					for (cf in md.statics.orderedStatics)
						if (cf.name == tsub) {
							if (!TypeFunctions.hasClassFieldFlag(cf, CfPublic))
								throw new ContextError("Importing private declarations from a module is not allowed", p);
							return;
						}
				}
				// Try the main type's static, then report available fields. Modules without a main type use
				// ImportCheck.failUsefully.
				var tmain = hxc.filters.ImportCheck.namedType(md, mpath.name);
				if (tmain == null)
					throw new ContextError(hxc.filters.ImportCheck.failUsefully(md, tsub), p);
				if (addStaticInit(tmain, tsub))
					return;
				var names = hxc.filters.ImportCheck.foldiNames;
				var parent:String, kind = "field", candidates:Array<String>;
				switch (TypeFunctions.resolveTypedef(tmain)) {
					case TClassDecl(c):
						parent = "Class<" + Context.sTypePath(c.path) + ">";
						candidates = names([for (k in c.statics.keys()) k]);
					case TAbstractDecl(a) if (a.impl != null):
						parent = "Abstract<" + Context.sTypePath(md.path) + ">";
						candidates = names([for (k in a.impl.statics.keys()) k]);
					case TEnumDecl(e):
						parent = "Enum<" + Context.sTypePath(md.path) + ">";
						candidates = names([for (k in e.constrs.keys()) k]);
					case _:
						parent = "Module " + Context.sTypePath(md.path);
						kind = "field or subtype";
						candidates = md.statics == null ? [] : names([for (k in md.statics.statics.keys()) k]);
				}
				ctx.addDiagnostic(hxc.core.StringError.stringError(tsub, candidates, parent + " has no " + kind + " " + tsub), p);
			});
		}
		switch (imp.mode) {
			case IAll:
				// Without the wildcard, an uppercase segment identifies a type rather than a package.
				var split = splitImportPath(parts);
				// Prepend package wildcards so later declarations win; type wildcards do not enter this list.
				if (split == null && parts.length > 0) {
					imports.wildcards.unshift({pack: parts.slice(0, parts.length - 1), name: parts[parts.length - 1]});
					imports.wildcardImp.unshift(impIdx);
				}
				// Type wildcards defer global registration until the type builds. Include statics or enum
				// constructors except those tagged @:noImportGlobal.
				if (split != null && split.field == null) {
					var wpath = split.modulePath, wsub = split.sub, wIdx = impIdx;
					contextInitAdd(function() {
						var mt = try ctx.getType(wpath, declPos, wsub) catch (_:Dynamic) return;
						// Follow typedefs before static lookup; report types that still offer no statics.
						switch (mt) {
							case TTypeDecl(td):
								try
									mt = TypeFunctions.moduleTypeOfType(TypeFunctions.follow(td.type))
								catch (_:Dynamic) {}
							case _:
						}
						inline function put(name:String)
							imports.globals.set(name, {
								ownerPath: wpath,
								ownerSub: wsub,
								field: name,
								impIdx: wIdx
							});
						switch (mt) {
							case TClassDecl(cl) | TAbstractDecl({impl: cl}) if (cl != null):
								try {
									hxc.typing.TypeResolve.resolveModule(ctx, cl.module);
									hxc.typing.TypeResolve.forceQueuedBuild(cl);
								} catch (e:Dynamic)
									hxc.core.TypingError.FatalError.pass(e);
								for (cf in cl.orderedStatics)
									if (!TypeFunctions.hasMeta(":noImportGlobal", cf.meta))
										put(cf.name);
							case TEnumDecl(en):
								try
									hxc.typing.TypeResolve.resolveModule(ctx, en.module)
								catch (e:Dynamic)
									hxc.core.TypingError.FatalError.pass(e);
								for (name in en.names)
									if (!TypeFunctions.hasMeta(":noImportGlobal", en.constrs.get(name).meta))
										put(name);
							case _:
								throw new ContextError("No statics to import from this type", declPos);
						}
					});
				}
			case INormal:
				var split = splitImportPath(parts);
				if (split == null)
					return;
				deferStaticImport(split, declPos);
				if (split.field != null) {
					imports.globals.set(split.field, {
						ownerPath: split.modulePath,
						ownerSub: split.sub,
						field: split.field,
						impIdx: impIdx
					});
					return;
				}
				var short = split.sub != null ? split.sub : split.modulePath.name;
				var ni:hxc.context.Context.ImportedName = {modulePath: split.modulePath, sub: split.sub, impIdx: impIdx};
				imports.names.set(short, ni);
				imports.order.push(ni);
			case IAsName(alias):
				var split = splitImportPath(parts);
				if (split == null)
					return;
				deferStaticImport(split, declPos);
				if (split.field != null) {
					imports.globals.set(alias.name, {
						ownerPath: split.modulePath,
						ownerSub: split.sub,
						field: split.field,
						impIdx: impIdx
					});
					return;
				}
				var ni:hxc.context.Context.ImportedName = {
					modulePath: split.modulePath,
					sub: split.sub,
					aliased: true,
					aliasName: alias.name,
					aliasPos: alias.pos,
					impIdx: impIdx
				};
				imports.names.set(alias.name, ni);
				imports.order.push(ni);
		}
	}

	public static function bindUsing(m:ModuleDef, imports:hxc.context.Context.ModuleImports, path:Array<PlacedName>, impIdx:Int):Void {
		var parts = [for (pn in path) pn.name];
		var split = splitImportPath(parts);
		if (split == null)
			return;
		var short = split.sub != null ? split.sub : split.modulePath.name;
		var namedModulePath = split.modulePath;
		if (split.sub != null && split.modulePath.pack.length == 0 && m.path.pack.length > 0)
			namedModulePath = {pack: m.path.pack, name: split.modulePath.name};
		var ni:hxc.context.Context.ImportedName = {
			modulePath: namedModulePath,
			sub: split.sub,
			impIdx: impIdx,
			fromUsing: true
		};
		imports.names.set(short, ni);
		imports.order.push(ni);
		function usingPath(modulePath:Path):Path {
			return split.sub != null ? {pack: modulePath.pack.concat([modulePath.name]), name: split.sub} : modulePath;
		}
		if (split.modulePath.pack.length == 0 && m.path.pack.length > 0) {
			var localModulePath:hxc.core.Globals.Path = {pack: m.path.pack, name: split.modulePath.name};
			imports.usings.push(usingPath(localModulePath));
			imports.usingImp.push(impIdx);
		}
		imports.usings.push(usingPath(split.modulePath));
		imports.usingImp.push(impIdx);
	}

	static function createModuleTypes_(ctx:Context, m:ModuleDef, tdecls:Array<TypeDecl>, keepTypes:Bool, queueBuilds:Bool, deferGlobalMeta:Bool = false):Void {
		var decls:Array<ModuleType> = [];
		var statics:Array<{d:Definition<PlacedAccess, ClassFieldKind>, p:Position}> = [];
		var hasDeclaration = false;

		var imports = new hxc.context.Context.ModuleImports(new StringMap(), [], []);

		// Answer the segment containing the cursor. Load its module at the whole declaration position so
		// unresolved imports report the entire statement.
		function checkPathDisplay(path:Array<PlacedName>, declPos:Position):Void {
			// Hover resolves module and subtype segments as types; usage and implementation display fields
			// or raise type paths. Signature-help field branches return no answer.
			var otherMode = hxc.typing.Typer.displayUsage || hxc.typing.Typer.displayImplementation || hxc.typing.Typer.displaySignature;
			if (hxc.typing.Typer.displayHover
				|| hxc.typing.Typer.displayTypeDefinition
				|| hxc.typing.Typer.displayDefinition
				|| otherMode) {
				var pack:Array<String> = [];
				var mod:Null<String> = null;
				var sub:Null<String> = null;
				// Display a trailing static segment as an ordinary access on its module type or subtype.
				function staticField(typeName:String, field:String, fp:Position):Void {
					var m2 = try loadModuleOpt(ctx, {pack: pack, name: mod}, fp) catch (_:Dynamic) null;
					if (m2 == null)
						return;
					// Build the class before display; merely loaded field signatures still contain open
					// monomorphs.
					try
						hxc.typing.TypeResolve.resolveModule(ctx, m2)
					catch (e:Dynamic)
						hxc.core.TypingError.FatalError.pass(e);
					try
						hxc.typing.TypeFields.installLazy(ctx)
					catch (e:Dynamic)
						hxc.core.TypingError.FatalError.pass(e);
					for (mt in m2.types) {
						var c:Null<TClass> = switch (mt) {
							case TClassDecl(c2) if (c2.path.name == typeName): c2;
							case TAbstractDecl(a) if (a.impl != null && a.path.name == typeName): a.impl;
							case _: null;
						};
						if (c == null)
							continue;
						hxc.typing.TypeResolve.forceQueuedBuild(c);
						var cf = c.statics.get(field);
						if (cf != null) {
							try
								hxc.typing.TypeFields.forceFieldBody(ctx, c, cf)
							catch (e:Dynamic)
								hxc.core.TypingError.FatalError.pass(e);
							// Use the captured declaration position for field display, not the matched path segment's
							// position.
							hxc.typing.Typer.displayClassField(c, false, cf, declPos);
							// Usage and implementation only set the search subject; other field-display modes unwind
							// with their answer.
							if (!otherMode)
								throw new hxc.compiler.DisplayXml.DisplayRaised();
						}
					}
				}
				for (part in path) {
					var isLower = part.name.length > 0 && part.name.charCodeAt(0) >= "a".code && part.name.charCodeAt(0) <= "z".code;
					if (mod != null && sub != null) {
						if (hxc.typing.Typer.atDisplayPos(part.pos))
							staticField(sub, part.name, part.pos);
						return;
					}
					if (mod != null) {
						if (hxc.typing.Typer.atDisplayPos(part.pos)) {
							// A lowercase segment following the module names a static of its main type, not a subtype.
							if (isLower)
								staticField(mod, part.name, part.pos);
							else {
								var m2 = try loadModuleOpt(ctx, {pack: pack, name: mod}, part.pos) catch (_:Dynamic) null;
								if (m2 != null)
									for (mt in m2.types)
										if (TypeFunctions.tPath(mt).name == part.name) {
											// Subtype definition answers span the whole declaration rather than only its name.
											if (hxc.typing.Typer.displayDefinition || hxc.typing.Typer.displayTypeDefinition) {
												hxc.typing.Typer.displayFound = [TypeFunctions.tInfos(mt).pos];
												throw new hxc.compiler.DisplayXml.DisplayRaised();
											} else if (otherMode) {
												throw new hxc.parser.Parser.TypePathCompletion(pack.copy(), mod, true, part.pos);
											}
											hxc.typing.Typer.displayModuleType(ctx, mt, part.pos);
											throw new hxc.compiler.DisplayXml.DisplayRaised();
										}
							}
							return;
						}
						if (isLower)
							return;
						sub = part.name;
						continue;
					}
					if (isLower) {
						pack.push(part.name);
						continue;
					}
					if (hxc.typing.Typer.atDisplayPos(part.pos)) {
						// Let module-load failures propagate at the declaration position. On the module segment,
						// unresolved imports report the complete statement.
						var m2 = loadModule(ctx, {pack: pack, name: part.name}, declPos);
						if (otherMode)
							throw new hxc.parser.Parser.TypePathCompletion(pack.copy(), null, true, part.pos);
						// A module definition goes to its file, even when no same-named type exists.
						if (hxc.typing.Typer.displayDefinition || hxc.typing.Typer.displayTypeDefinition) {
							hxc.typing.Typer.displayFound = [new Position(m2.extra.file, 0, 0)];
							throw new hxc.compiler.DisplayXml.DisplayRaised();
						}
						// Module hover returns the first same-named type over the import declaration; continue when
						// no such type exists.
						for (mt in m2.types)
							if (TypeFunctions.tPath(mt).name == part.name) {
								hxc.typing.Typer.displayModuleType(ctx, mt, declPos);
								throw new hxc.compiler.DisplayXml.DisplayRaised();
							}
						return;
					}
					mod = part.name;
				}
				return;
			}
			if (!hxc.typing.Typer.displayToplevel && !hxc.typing.Typer.displayToplevelJson)
				return;
			var pack:Array<String> = [];
			var mod:Null<String> = null;
			var sub:Null<String> = null;
			for (part in path) {
				var isLower = part.name.length > 0 && part.name.charCodeAt(0) >= "a".code && part.name.charCodeAt(0) <= "z".code;
				var here = hxc.typing.Typer.atDisplayPos(part.pos);
				if (mod != null && sub != null) {
					if (here)
						throw new hxc.parser.Parser.TypePathCompletion(pack.concat([mod]), sub, true, part.pos);
					return;
				}
				if (mod != null && isLower) {
					if (here)
						throw new hxc.parser.Parser.TypePathCompletion(pack.concat([mod]), mod, true, part.pos);
					return;
				}
				if (mod != null) {
					if (here)
						throw new hxc.parser.Parser.TypePathCompletion(pack.copy(), mod, true, part.pos);
					sub = part.name;
					continue;
				}
				if (isLower) {
					// A single package segment completes all in-scope types; longer paths complete their parent
					// package.
					if (here) {
						if (pack.length == 0)
							hxc.typing.TypeResolve.answerTypeHintCompletion(ctx, part.pos, part.name, 8);
						throw new hxc.parser.Parser.TypePathCompletion(pack.copy(), null, true, part.pos);
					}
					pack.push(part.name);
					continue;
				}
				if (here)
					throw new hxc.parser.Parser.TypePathCompletion(pack.copy(), null, true, part.pos);
				mod = part.name;
			}
		}

		function queuePathDisplay(run:Void->Void):Void {
			if (hxc.parser.Parser.displayFile != null)
				imports.pathDisplay.push({seq: imports.importPositions.length, run: run});
		}

		function recordImport(imp:Import, declPos:Position):Void {
			// An empty import path completes the same in-scope type set as a type hint.
			if (imp.path.length == 0 && imp.mode.match(INormal)) {
				// Use an empty subject at the declaration end so CRImport inserts without replacing text.
				queuePathDisplay(function() hxc.typing.TypeResolve.answerTypeHintCompletion(ctx, new Position(declPos.file, declPos.max, declPos.max), null,
					8));
				return;
			}
			var ipath = imp.path;
			queuePathDisplay(function() checkPathDisplay(ipath, declPos));
			imports.rawImports.unshift(imp);
			var impIdx = imports.addImportPosition(declPos);
			bindImport(ctx, m, imports, imp, declPos, impIdx, function(f) ctx.contextInitAdd(m, f));
		}

		function recordUsing(path:Array<PlacedName>, declPos:Position):Void {
			if (path.length == 0) {
				// An empty using path inserts at the declaration end with CRUsing.
				queuePathDisplay(function() hxc.typing.TypeResolve.answerTypeHintCompletion(ctx, new Position(declPos.file, declPos.max, declPos.max), null,
					9));
				return;
			}
			queuePathDisplay(function() checkPathDisplay(path, declPos));
			var impIdx = imports.addImportPosition(declPos);
			// Load using modules in declaration order alongside imports so unresolved usings report at their
			// declared position.
			imports.rawUsings.push({path: path, pos: declPos, idx: impIdx});
			bindUsing(m, imports, path, impIdx);
		}

		// Record the duplicate-name error, then raise Previous declaration here one level deeper at the
		// original declaration.
		function checkName(name:String, p:Position):Void {
			function err(prevPos:Position):Void {
				ctx.addDiagnostic("Name " + name + " is already defined in this module", p);
				throw new ContextError("... Previous declaration here", prevPos, 1);
			}
			for (t2 in decls) {
				if (TypeFunctions.tPath(t2).name == name)
					err(TypeFunctions.tInfos(t2).namePos);
			}
			for (s in statics) {
				if (s.d.dName.name == name)
					err(s.d.dName.pos);
			}
		}

		function hasAccess(flags:Array<PlacedAccess>, a:Access):Bool {
			for (f in flags)
				if (f.access == a)
					return true;
			return false;
		}

		// Check module fields against types here. The module-fields class build handles field collisions
		// after merging overloads.
		function checkStaticName(d:Definition<PlacedAccess, ClassFieldKind>):Void {
			for (t2 in decls) {
				if (TypeFunctions.tPath(t2).name == d.dName.name) {
					ctx.addDiagnostic("Name " + d.dName.name + " is already defined in this module", d.dName.pos);
					throw new ContextError("... Previous declaration here", TypeFunctions.tInfos(t2).namePos, 1);
				}
			}
		}

		// Private types live under the module's package plus `_<Module>`.
		function makePath(name:String, priv:Bool, p:Position):Path {
			checkName(name, p);
			if (name != m.path.name) {
				if (name.length == 0)
					ctx.addDiagnostic("Type name must not be empty.", p);
				else if (hxc.ast.Ast.isLowerIdent(name))
					ctx.addDiagnostic("Type name should start with an uppercase letter: \"" + name + "\"", p);
				else if (StringTools.startsWith(name, "$"))
					ctx.addDiagnostic("Type names starting with a dollar are not allowed: \"" + name + "\"", p);
				else if (!hxc.core.StringHelper.isValidIdentifier(name))
					ctx.addDiagnostic("\"" + hxc.core.StringHelper.sEscape(name) + "\" is not a valid type name.", p);
			}
			return priv ? {pack: m.path.pack.concat(["_" + m.path.name]), name: name} : {pack: m.path.pack, name: name};
		}

		for (decl in tdecls) {
			var p = decl.pos;
			switch (decl.decl) {
				case EImport(imp):
					if (hasDeclaration)
						throw new ContextError("import and using may not appear after a declaration", p);
					recordImport(imp, p);

				case EUsing(path):
					if (hasDeclaration)
						throw new ContextError("import and using may not appear after a declaration", p);
					recordUsing(path, p);

				case EStatic(d):
					checkStaticName(d);
					hasDeclaration = true;
					statics.push({d: d, p: p});

				case EClass(d):
					var name = d.dName.name;
					hasDeclaration = true;
					var priv = hasClassFlag(d.dFlags, HPrivate);
					var path = makePath(name, priv, d.dName.pos);
					var patch = applyTypePatches(ctx, path, d.dMeta, d.dData);
					// A patch makes a new declaration: the parsed one may be the server's cached copy,
					// which must stay
					// unchanged. Writing into it would leak the patch into the cache, where class-path
					// completion reads
					// it back and each load applies it again.
					if (patch.meta != d.dMeta || patch.fields != d.dData)
						d = {
							dName: d.dName,
							dDoc: d.dDoc,
							dParams: d.dParams,
							dMeta: patch.meta,
							dFlags: d.dFlags,
							dData: patch.fields
						};
					var c = TypeFunctions.mkClass(m, path, p, d.dName.pos);
					ctx.classPatchMarks.set(c, {path: path, seen: ctx.typePatches.length});
					// forceBuild initializes heritage and fields once, returning Building on reentry. Synthetic
					// shells remain Built.
					c.build = function():BuildState return hxc.typing.TypeResolve.forceBuild(ctx, c);
					c.module = m;
					c.isPrivate = priv;
					c.doc = d.dDoc;
					c.meta = d.dMeta.copy();
					// A class carrying @:inheritDoc collects the docs it inherits once its heritage is
					// connected.
					if (TypeFunctions.hasMeta(":inheritDoc", d.dMeta)) {
						var cDoc = c;
						ctx.delay(Context.PConnectField, function() hxc.typing.InheritDoc.buildClassDoc(ctx, cDoc));
					}
					// On Java and C#, a non-extern type's @:strict entries are rewritten into the @:meta
					// the generator
					// emits annotations from. CExtern is read inside the delayed closure because the class
					// flags are set
					// just below this point.
					switch (ctx.platform) {
						case Java | Cs:
							var cStrict = c;
							ctx.delay(Context.PTypeField, function() {
								if (!TypeFunctions.hasClassFlag(cStrict, CExtern))
									hxc.typing.StrictMeta.checkClass(ctx, cStrict);
							});
						case _:
					}
					// PASS-1 structural type params: set
					// here so any module referencing this type sees its arity immediately.
					c.params = hxc.typing.Typeload.typeTypeParams(ctx, path, d.dParams, null, TPHType, m);
					if (hasClassFlag(d.dFlags, HAbstract))
						TypeFunctions.addClassFlag(c, CAbstract);
					for (f in d.dFlags)
						switch (f) {
							case HExtern: TypeFunctions.addClassFlag(c, CExtern);
							case HInterface: TypeFunctions.addClassFlag(c, CInterface);
							case HFinal: TypeFunctions.addClassFlag(c, CFinal);
							case _:
						}
					if (TypeFunctions.hasMeta(":final", c.meta))
						TypeFunctions.addClassFlag(c, CFinal);
					if (TypeFunctions.hasClassFlag(c, CInterface) && TypeFunctions.hasMeta(":structInit", c.meta))
						ctx.addDiagnostic("@:structInit is not allowed on interfaces", TypeFunctions.getMeta(":structInit", c.meta).pos);
					// KGenericBuild retains syntax fields for getBuildFields; ordinary @:generic classes use
					// KGeneric.
					if (TypeFunctions.hasMeta(":genericBuild", c.meta)) {
						if (ctx.isMacro)
							throw new ContextError("@:genericBuild cannot be used in macros", d.dName.pos);
						c.kind = KGenericBuild(d.dData);
					} else if (TypeFunctions.hasMeta(":generic", c.meta) && c.params.length > 0)
						c.kind = KGeneric;
					// Identify haxe.macro.MacroType by path after metadata kinds so KMacroType takes precedence.
					if (path.name == "MacroType" && path.pack.length == 2 && path.pack[0] == "haxe" && path.pack[1] == "macro")
						c.kind = KMacroType;
					// Register field shells before resolving their types and bodies.
					registerFields(c, d.dData, ctx);
					decls.push(TClassDecl(c));
					ctx.declSet(Context.pathKey(path), {decl: EClass(d), pos: p});

				case EEnum(d):
					var name = d.dName.name;
					hasDeclaration = true;
					var priv = hasEnumFlag(d.dFlags, EPrivate);
					var path = makePath(name, priv, p);
					// Reject @:fakeEnum at the enum declaration position, excluding metadata.
					if (TypeFunctions.hasMeta(":fakeEnum", d.dMeta))
						throw new ContextError("@:fakeEnum enums is no longer supported in Haxe 4, use extern enum abstract instead", p);
					var patch = applyTypePatches(ctx, path, d.dMeta);
					for (p in ctx.typePatches)
						if (p.path.name == path.name && sameArray(p.path.pack, path.pack) && p.field != null)
							throw new ContextError("Field type patch not supported for enums", d.dName.pos);
					// A patch makes a new declaration: the parsed one may be the server's cached copy,
					// which must stay
					// unchanged. Writing into it would leak the patch into the cache, where class-path
					// completion reads
					// it back and each load applies it again.
					if (patch.meta != d.dMeta)
						d = {
							dName: d.dName,
							dDoc: d.dDoc,
							dParams: d.dParams,
							dMeta: patch.meta,
							dFlags: d.dFlags,
							dData: d.dData
						};
					var e:TEnum = {
						path: path,
						module: m,
						pos: p,
						namePos: d.dName.pos,
						doc: d.dDoc,
						meta: d.dMeta.copy(),
						params: hxc.typing.Typeload.typeTypeParams(ctx, path, d.dParams, null, TPHType, m),
						usings: [],
						restore: function() {},
						isPrivate: priv,
						isExtern: hasEnumFlag(d.dFlags, EExtern),
						constrs: new StringMap<TEnumField>(),
						names: [],
						type: enumModuleType(m, path, p)
					};
					if (TypeFunctions.hasMeta(":inheritDoc", d.dMeta)) {
						var eDoc = e;
						ctx.delay(Context.PConnectField, function() hxc.typing.InheritDoc.buildEnumDoc(ctx, eDoc));
					}
					// the enum half of the same pass.
					switch (ctx.platform) {
						case Java | Cs:
							var eStrict = e;
							ctx.delay(Context.PTypeField, function() {
								if (!eStrict.isExtern)
									hxc.typing.StrictMeta.checkEnum(ctx, eStrict);
							});
						case _:
					}
					decls.push(TEnumDecl(e));
					ctx.declSet(Context.pathKey(path), {decl: EEnum(d), pos: p});

				case ETypedef(d):
					var name = d.dName.name;
					checkName(name, p);
					hasDeclaration = true;
					var priv = hasEnumFlag(d.dFlags, EPrivate); // ETypedef uses EnumFlag in the AST
					var path = makePath(name, priv, p);
					var t = TypeFunctions.mkTypedef(m, path, p, d.dName.pos, TypeFunctions.mkMono());
					t.doc = d.dDoc;
					t.isPrivate = priv;
					t.meta = d.dMeta.copy();
					t.params = hxc.typing.Typeload.typeTypeParams(ctx, path, d.dParams, null, TPHType, m);
					decls.push(TTypeDecl(t));
					ctx.declSet(Context.pathKey(path), {decl: ETypedef(d), pos: p});

				case EAbstract(d):
					var name = d.dName.name;
					checkName(name, d.dName.pos);
					var priv = hasAbstractFlag(d.dFlags, AbPrivate);
					var path = makePath(name, priv, p);
					// A type patch on an abstract reaches its fields and the metadata of its implementation
					// class, not the abstract's own metadata.
					var patch = applyTypePatches(ctx, path, d.dMeta, d.dData);
					var patchMeta = patch.meta.slice(d.dMeta.length);
					// A patch makes a new declaration: the parsed one may be the server's cached copy,
					// which must stay
					// unchanged. Writing into it would leak the patch into the cache, where class-path
					// completion reads
					// it back and each load applies it again.
					if (patch.fields != d.dData)
						d = {
							dName: d.dName,
							dDoc: d.dDoc,
							dParams: d.dParams,
							dMeta: d.dMeta,
							dFlags: d.dFlags,
							dData: patch.fields
						};
					var a:TAbstract = {
						path: path,
						module: m,
						pos: p,
						namePos: d.dName.pos,
						isPrivate: priv,
						doc: d.dDoc,
						meta: d.dMeta.copy(),
						params: hxc.typing.Typeload.typeTypeParams(ctx, path, d.dParams, null, TPHType, m),
						usings: [],
						restore: function() {},
						ops: [],
						unops: [],
						impl: null,
						thisType: TypeFunctions.mkMono(),
						from: [],
						fromField: [],
						to: [],
						toField: [],
						array: [],
						read: null,
						write: null,
						call: null,
						isEnum: hasAbstractFlag(d.dFlags, AbEnum) || TypeFunctions.hasMeta(":enum", d.dMeta)
					};
					// Inject :enum for enum abstracts lacking it; explicit @:enum instead reports deprecation.
					if (a.isEnum && !TypeFunctions.hasMeta(":enum", a.meta))
						a.meta = ([{name: ":enum", params: [], pos: Position.nullPos}] : Metadata).concat(a.meta)
					else if (TypeFunctions.hasMeta(":enum", d.dMeta))
						ctx.warning(hxc.core.WarningList.Warning.WDeprecatedEnumAbstract, hxc.core.WarningList.fromMeta(d.dMeta),
							"`@:enum abstract` is deprecated in favor of `enum abstract`", TypeFunctions.getMeta(":enum", d.dMeta).pos);
					if (TypeFunctions.hasMeta(":inheritDoc", a.meta)) {
						var aDoc = a;
						ctx.delay(Context.PConnectField, function() hxc.typing.InheritDoc.buildAbstractDoc(ctx, aDoc));
					}
					decls.push(TAbstractDecl(a));
					ctx.declSet(Context.pathKey(path), {decl: EAbstract(d), pos: p});

					var isCore = TypeFunctions.hasMeta(":coreType", a.meta);
					if (!(d.dData.length == 0 && isCore)) {
						var aTParams:Array<TypeParamOrConst> = [
							for (tp in d.dParams)
								TPType({ct: CTPath({
									tpackage: [],
									tname: tp.tpName.name,
									tparams: [],
									tsub: null
								}), pos: p})
						];
						var aT:TypeHint = hxc.typing.Typeload.synthesizedHint({ct: CTPath({
							tpackage: [],
							tname: d.dName.name,
							tparams: aTParams,
							tsub: null
						}), pos: p});
						var thisT:TypeHint = aT;
						for (fl in d.dFlags)
							switch (fl) {
								case AbOver(t):
									thisT = t;
									break;
								case _:
							}
						var implFields:Array<ClassField> = [for (f in d.dData) transformAbstractField(thisT, aT, a, f, ctx)];
						// Process the synthetic private implementation through the ordinary class pipeline, including
						// structural registration, type resolution and body typing.
						var implName = d.dName.name + "_Impl_";
						if (!hxc.core.StringHelper.isValidIdentifier(implName)
							&& !StringTools.startsWith(implName, "$")
							&& implName.length > 0
							&& !hxc.ast.Ast.isLowerIdent(implName))
							ctx.addDiagnostic("\"" + hxc.core.StringHelper.sEscape(implName) + "\" is not a valid type name.", p);
						var implPath:Path = {pack: m.path.pack.concat(["_" + m.path.name]), name: implName};
						// Copy whitelisted metadata in reverse order, including injected :enum. Keep @:keep on the
						// abstract so unused implementation classes can be removed.
						var implMeta:Array<hxc.ast.Ast.MetadataEntry> = [
							for (mm in a.meta)
								if (mm.name == ":using" || mm.name == ":build" || mm.name == ":coreApi" || mm.name == ":allow" || mm.name == ":access"
									|| mm.name == ":enum" || mm.name == ":dce" || mm.name == ":native" || mm.name == ":hlNative" || mm.name == ":jsRequire"
									|| mm.name == ":pythonImport" || mm.name == ":expose" || mm.name == ":deprecated" || mm.name == ":phpGlobal"
									|| mm.name == ":publicFields") mm
						];
						implMeta.reverse();
						implMeta = implMeta.concat(patchMeta);
						var implDef:Definition<ClassFlag, Array<ClassField>> = {
							// Use the abstract name's position for the implementation class; a declaration-wide span
							// would create false display matches on keywords and braces.
							dName: {name: implName, pos: d.dName.pos},
							dDoc: null,
							dParams: [],
							dMeta: implMeta,
							dFlags: [HPrivate],
							dData: implFields
						};
						var implDecl:TypeDef = EClass(implDef);
						var c = TypeFunctions.mkClass(m, implPath, p, d.dName.pos);
						c.build = function():BuildState return Built;
						c.module = m;
						c.meta = implMeta;
						c.isPrivate = true;
						c.kind = KAbstractImpl(a);
						ctx.classPatchMarks.set(c, {path: path, seen: ctx.typePatches.length});
						TypeFunctions.addClassFlag(c, CFinal);
						registerFields(c, implFields, ctx);
						decls.push(TClassDecl(c));
						ctx.declSet(Context.pathKey(implPath), {decl: implDecl, pos: p});
						a.impl = c;
					}
			}
		}

		if (statics.length > 0) {
			// Use a zero-width position to mark the start of module statics.
			var firstPos = hxc.core.Globals.mkZeroRangePos(statics[0].p);
			var fieldsPath = makePath(m.path.name + "_Fields_", true, firstPos);
			var fields:Array<ClassField> = [
				for (s in statics)
					{
						cffName: s.d.dName,
						cffDoc: s.d.dDoc,
						cffPos: s.p,
						cffMeta: s.d.dMeta,
						cffAccess: [({access: AStatic, pos: Position.nullPos} : PlacedAccess)].concat(s.d.dFlags),
						cffKind: s.d.dData
					}
			];
			var c = TypeFunctions.mkClass(m, fieldsPath, firstPos, firstPos);
			c.isPrivate = true;
			// Set CFinal before registerFields so visibility checks see it.
			c.kind = KModuleFields(m);
			TypeFunctions.addClassFlag(c, CFinal);
			// The eagerly built module-fields shell is loadable; its build hook returns Built.
			c.build = function():BuildState return Built;
			// The module fields class registers its fields like any other class, so registerFields needs
			// the
			// context: without it platformConfig.supportsOverload is unreachable, and a module-level
			// `overload function` is rejected on Java as if the target had no native overloads.
			registerFields(c, fields, ctx);
			decls.push(TClassDecl(c));
			ctx.declSet(Context.pathKey(fieldsPath), {
				decl: EClass({
					dName: {name: fieldsPath.name, pos: firstPos},
					dDoc: null,
					dParams: [],
					dMeta: [],
					dFlags: [HPrivate],
					dData: fields
				}),
				pos: firstPos
			});
			m.statics = c;
		}

		if (keepTypes)
			m.types = m.types.concat(decls)
		else
			m.types = decls;
		if (!deferGlobalMeta)
			applyGlobalMetadata(ctx, m, decls);
		if (queueBuilds)
			queueClassBuilds(ctx, decls);
		ctx.moduleImports.set(Context.pathKey(m.path), imports);

		// Build import alias typedefs before their first use so display requests on the alias name have
		// an answer.
		for (ni in imports.order)
			if (ni.aliased == true && ni.aliasName != null && ni.aliasPos != null && hxc.typing.Typer.atDisplayPos(ni.aliasPos))
				try
					resolveNamedImportType(ctx, m, ni.aliasName, ni.aliasPos)
				catch (_:Dynamic) {}
		// Share import records so later usage marks remain visible on the module.
		m.extra.display.importPositions = imports.importPositions;
	}

	// Applies Compiler.addGlobalMetadata: every type (and field) whose dot path matches a registered
	// filter gains the metadata. A type gets its global metadata when module resolution reaches its
	// declaration, which is after every import and after the display check on the declaration's name, so
	// neither of those answers sees it. A null [mt] applies whatever is still pending.
	public static function applyPendingGlobalMeta(ctx:Context, m:ModuleDef, mt:Null<ModuleType>):Void {
		var pending = m == null ? null : m.hxcGlobalMetaPending;
		if (pending == null)
			return;
		if (mt == null) {
			m.hxcGlobalMetaPending = null;
			applyGlobalMetadata(ctx, m, pending);
			return;
		}
		for (i in 0...pending.length) {
			var same = switch [pending[i], mt] {
				case [TClassDecl(x), TClassDecl(y)]: x == y;
				case [TEnumDecl(x), TEnumDecl(y)]: x == y;
				case [TTypeDecl(x), TTypeDecl(y)]: x == y;
				case [TAbstractDecl(x), TAbstractDecl(y)]: x == y;
				case _: false;
			};
			if (!same)
				continue;
			var one = pending.splice(i, 1);
			applyGlobalMetadata(ctx, m, one);
			return;
		}
	}

	static function applyGlobalMetadata(ctx:Context, m:ModuleDef, decls:Array<ModuleType>):Void {
		if (ctx.globalMetadata.length == 0)
			return;
		// Apply global metadata only to the host world; macro-world copies must not run host metadata
		// builds again.
		if (ctx.isMacro)
			return;
		for (mt in decls) {
			var info = TypeFunctions.tInfos(mt);
			var sl1 = hxc.ast.Ast.fullDotPath2(m.path, info.path);
			for (g in ctx.globalMetadata)
				if (g.toTypes && hxc.ast.Ast.matchPath(g.recursive, sl1, g.filter))
					switch (mt) {
						case TClassDecl(c):
							c.meta = c.meta.after([g.meta]);
						case TEnumDecl(e):
							e.meta = e.meta.after([g.meta]);
						case TTypeDecl(t):
							t.meta = t.meta.after([g.meta]);
						case TAbstractDecl(a):
							a.meta = a.meta.after([g.meta]);
					}
			switch (mt) {
				case TClassDecl(c):
					function applyField(cf:TClassField):Void {
						for (g in ctx.globalMetadata)
							if (g.toFields && hxc.ast.Ast.matchPath(g.recursive, sl1.concat([cf.name]), g.filter))
								cf.meta = cf.meta.after([g.meta]);
					}
					for (cf in c.orderedFields)
						applyField(cf);
					for (cf in c.orderedStatics)
						applyField(cf);
					if (c.constructor != null)
						applyField(c.constructor);
				case _:
			}
		}
	}

	// The context has to reach registerFields here for the same reason the module fields class needs it:
	// without it platformConfig.supportsOverload is unreachable, and what allows `overload` on a non-extern
	// method for a native-overload target. Registering a rewritten class without it THREW on any overload
	// method, which surfaced as a bare "Build failure" on every test class that declares one.
	public static function rebuildFields(c:TClass, fields:Array<ClassField>, ?ctx:Context):Void {
		c.fields = new StringMap<TClassField>();
		c.statics = new StringMap<TClassField>();
		c.orderedFields = [];
		c.orderedStatics = [];
		c.constructor = null;
		c.initField = null;
		// Drop diagnostics from the replaced field list; check the new fields during resolution.
		if (ctx != null)
			ctx.dropFieldDiagnostics(c);
		registerFields(c, fields, ctx);
	}

	static function classFieldIsStatic(c:TClass, cff:ClassField):Bool {
		var isStatic = false;
		for (a in cff.cffAccess)
			if (a.access == AStatic)
				isStatic = true;
		if (!isStatic)
			switch (c.kind) {
				case KAbstractImpl(_) if (cff.cffName.name != "new"):
					isStatic = true;
				case _:
			}
		return isStatic;
	}

	static function classHasFieldDeclaration(c:TClass, cff:ClassField):Bool {
		var name = cff.cffName.name;
		if (!classFieldIsStatic(c, cff) && name == "new")
			return c.constructor != null;
		return TypeFunctions.declaredField(c, name, classFieldIsStatic(c, cff)) != null;
	}

	static function sameClassPath(a:Path, b:Path):Bool {
		return a.name == b.name && sameArray(a.pack, b.pack);
	}

	// Inside an abstract, a body-less function whose metadata makes the operation NATIVE (@:op,
	// @:arrayAccess, @:resolve, or any field of a @:coreType abstract) is a DECLARATION only and is never
	// added to the class, so it can repeat a name freely.
	// A function with no body (in the host a macro field has none) on an abstract field that allows no
	// expression is never added, unless the abstract is a @:coreType.
	static function isAbsImplDeclOnly(ctx:Null<Context>, c:TClass, cff:ClassField):Bool {
		var a = switch (c.kind) {
			case KAbstractImpl(ab): ab;
			case _: return false;
		};
		var hostMacro = false;
		if (ctx != null && !ctx.isMacro)
			for (acc in cff.cffAccess)
				if (acc.access == AMacro)
					hostMacro = true;
		switch (cff.cffKind) {
			case FFun(fd) if (fd.fExpr == null || hostMacro):
			case _:
				return false;
		}
		return !TypeFunctions.hasMeta(":coreType", a.meta) && hxc.typing.TypeResolve.abstractFieldAllowsNoExpr(a, cff);
	}

	// Unbuilt superclass instance fields are absent from lookup until their class builds.
	static function superHasInstanceField(sup:Null<{c:TClass, params:Array<T>}>, name:String):Bool {
		var cur = sup;
		while (cur != null) {
			if (cur.c.fields.exists(name))
				return true;
			cur = cur.c.superClass;
		}
		return false;
	}

	static function classFieldHasBody(cff:ClassField):Bool {
		return switch (cff.cffKind) {
			case FFun(f): f.fExpr != null;
			case FVar(_, e) | FProp(_, _, _, e): e != null;
		}
	}

	public static function refreshClassFieldsFromCurrentDefines(ctx:Context, c:TClass):Array<ClassField> {
		var file = c.module != null && c.module.extra != null ? c.module.extra.file : null;
		if (file == null || file == "" || !FileSystem.exists(file))
			return [];
		var src = Position.getFileContent(file);
		var pkg:Package = hxc.parser.Parser.parseModuleString(src, file, ctx.defines);
		reportDisplayParseError(ctx, file);
		if (!sameArray(pkg.pack, c.module.path.pack))
			return [];
		for (td in pkg.decls)
			switch (td.decl) {
				case EClass(d):
					var priv = hasClassFlag(d.dFlags, HPrivate);
					var path:Path = priv ? {pack: c.module.path.pack.concat(["_" + c.module.path.name]), name: d.dName.name} : {pack: c.module.path.pack,
						name: d.dName.name};
					if (!sameClassPath(path, c.path))
						continue;
					var changed:Array<ClassField> = [];
					var missing:Array<ClassField> = [];
					var entry = ctx.declOf(c.path, "ModuleLoader.refreshClassFieldsFromCurrentDefines");
					var oldD:Null<Definition<ClassFlag, Array<ClassField>>> = null;
					if (entry != null)
						switch (entry.decl) {
							case EClass(od): oldD = od;
							case _:
						}
					for (cff in d.dData) {
						if (!classHasFieldDeclaration(c, cff)) {
							missing.push(cff);
							changed.push(cff);
						} else if (oldD != null && classFieldHasBody(cff)) {
							for (i in 0...oldD.dData.length) {
								var old = oldD.dData[i];
								if (old.cffName.name == cff.cffName.name
									&& classFieldIsStatic(c, old) == classFieldIsStatic(c, cff)
									&& !classFieldHasBody(old)) {
									oldD.dData[i] = cff;
									changed.push(cff);
									break;
								}
							}
						}
					}
					if (missing.length > 0) {
						registerFields(c, missing, ctx);
						if (oldD != null)
							for (cff in missing)
								oldD.dData.push(cff);
					}
					return changed;
				case _:
			}
		return [];
	}

	public static function registerFields(c:TClass, fields:Array<ClassField>, ?ctx:Context):Void {
		function checkIfFeature(meta:Metadata):Array<String> {
			for (m in meta)
				if (m.name == ":ifFeature")
					return [
						for (p in m.params)
							switch (p.expr) {
								case EConst(CString(s, _)):
									s;
								case _:
									throw new ContextError("String expected", p.pos);
							}
					];
			return [];
		}
		var clIfFeature = checkIfFeature(c.meta);
		// Detect duplicate constructors within this declaration list only; build macros and abstract
		// implementations may register fresh lists on an existing class.
		var ctorRegistered = false;
		var declOnlyCfs = new haxe.ds.ObjectMap<TClassField, Bool>();
		for (cff in fields) {
			var isStatic = false;
			var isMacroField = false;
			var isExtern = false;
			var isFinalField = false;
			var explicitPublic = false, explicitPrivate = false;
			var overloadPos:Null<Position> = null;
			var abstractPos:Null<Position> = null;
			for (a in cff.cffAccess)
				switch (a.access) {
					case AStatic:
						isStatic = true;
					case AMacro:
						isMacroField = true;
					case AExtern:
						isExtern = true;
					case AFinal:
						isFinalField = true;
					case APublic:
						explicitPublic = true;
					case APrivate:
						explicitPrivate = true;
					case AOverload:
						overloadPos = a.pos;
					case AAbstract:
						abstractPos = a.pos;
					case _:
				}
			// Apply deprecated :final and :extern metadata, warning only at real positions. One metadata
			// traversal preserves warning order.
			for (m in cff.cffMeta) {
				var real = ctx != null && m.pos != null && !(m.pos.min < 0 && m.pos.max < 0 && m.pos.file == Position.nullPos.file);
				switch (m.name) {
					case ":final":
						isFinalField = true;
						if (real)
							ctx.warning(hxc.core.WarningList.Warning.WDeprecated, hxc.core.WarningList.fromMeta(cff.cffMeta),
								"`@:final` is deprecated in favor of `final`", m.pos);
					case ":extern":
						isExtern = true;
						if (real)
							ctx.warning(hxc.core.WarningList.Warning.WDeprecated, hxc.core.WarningList.fromMeta(cff.cffMeta),
								"`@:extern` is deprecated in favor of `extern`", m.pos);
					case _:
				}
			}
			var isAbstractImplMember = false;
			if (!isStatic)
				switch (c.kind) {
					case KAbstractImpl(_):
						isStatic = true;
						isAbstractImplMember = true;
					case _:
				}
			var isPublic = explicitPrivate ? false : (explicitPublic
				|| TypeFunctions.hasClassFlag(c, CExtern)
				|| TypeFunctions.hasClassFlag(c, CInterface)
				|| TypeFunctions.hasMeta(":publicFields", c.meta)
				|| (switch (c.kind) {
					case KModuleFields(_): true;
					case _: false;
				}));
			// Store member macros among statics in the macro context, while isStatic remains false for
			// member semantics and checks.
			var addAsStatic = isStatic || (isMacroField && ctx != null && ctx.isMacro);
			var cf = TypeFunctions.mkField(cff.cffName.name, TypeFunctions.mkMono(), cff.cffPos, cff.cffName.pos, isPublic, addAsStatic);
			// cf_name = fst cff.cff_name, a string a macro may have given
			cf.nameOrigin = Ast.fieldNameOrigin(cff);
			cf.doc = cff.cffDoc;
			// Its own array, as the type's (createModuleTypes_): the declaration may be the cached parse.
			cf.meta = cff.cffMeta.copy();
			// A bodiless method's argument @:strict, which buildArgs never puts on a variable.
			switch (cff.cffKind) {
				case FFun(fd) if (fd.fExpr == null):
					for (fa in fd.fArgs)
						for (m in fa.meta)
							if (m.name == ":strict") {
								if (cf.hxcArgStrict == null)
									cf.hxcArgStrict = [];
								cf.hxcArgStrict.push(m);
							}
				case _:
			}
			// Every abstract MEMBER (declared in the impl class and not static) is CfImpl, whatever its
			// kind.
			if (isAbstractImplMember)
				TypeFunctions.addClassFieldFlag(cf, CfImpl);
			// Set CfEnum on synthesized :enum fields so reads inline-fold and patterns participate in
			// exhaustiveness checks.
			if (TypeFunctions.hasMeta(":enum", cff.cffMeta))
				TypeFunctions.addClassFieldFlag(cf, CfEnum);
			if (TypeFunctions.hasMeta(":generic", cff.cffMeta)) {
				TypeFunctions.addClassFieldFlag(cf, CfGeneric);
			}
			if (isExtern)
				TypeFunctions.addClassFieldFlag(cf, CfExtern);
			if (isFinalField)
				TypeFunctions.addClassFieldFlag(cf, CfFinal);
			if (c.module != null) {
				for (s in clIfFeature)
					c.module.extra.ifFeature.unshift({
						name: s,
						cls: c,
						cf: cf,
						b: isStatic
					});
				for (s in checkIfFeature(cff.cffMeta))
					c.module.extra.ifFeature.unshift({
						name: s,
						cls: c,
						cf: cf,
						b: isStatic
					});
			}
			cf.kind = switch (cff.cffKind) {
				case FFun(_):
					var isInline = false, isDynamic = false, isMacro = false;
					for (a in cff.cffAccess)
						switch (a.access) {
							case AInline: isInline = true;
							case ADynamic: isDynamic = true;
							case AMacro: isMacro = true;
							case _:
						}
					Method(isMacro ? MethMacro : isInline ? MethInline : isDynamic ? MethDynamic : MethNormal);
				case FVar(_, _):
					// Inline variables are read-inline and write-never. Final instance fields permit constructor
					// writes; final statics permit none, and both carry CfFinal.
					var varInline = false;
					for (a in cff.cffAccess)
						if (a.access == AInline)
							varInline = true;
					varInline ? Var({read: AccInline, write: AccNever}) : isFinalField ? Var({read: AccNormal,
						write: isStatic ? AccNever : AccCtor}) : Var({read: AccNormal, write: AccNormal});
				case FProp(get, set, _, _):
					// Property reads and writes invoke get/set methods for AccCall. Defer display on accessor
					// names to PConnectField so sibling accessor methods exist.
					if (hxc.typing.Typer.atDisplayPos(get.pos) && get.name == "get")
						delayAccessorDisplay(ctx, c, "get_" + cff.cffName.name, get.pos, isStatic);
					if (hxc.typing.Typer.atDisplayPos(set.pos) && set.name == "set")
						delayAccessorDisplay(ctx, c, "set_" + cff.cffName.name, set.pos, isStatic);
					var vread = propAccess(get.name, true);
					var vwrite = propAccess(set.name, false);
					if (ctx != null) {
						// Report obsolete accessors after heritage resolves, retaining AccCall behavior.
						if (!knownPropAccess(get.name, true))
							ctx.deferFieldDiagnostic(c, cff.cffName.name + ": Custom property accessor is no longer supported, please use `get`", get.pos);
						if (!knownPropAccess(set.name, false))
							ctx.deferFieldDiagnostic(c, cff.cffName.name + ": Custom property accessor is no longer supported, please use `set`", set.pos);
						// Unlike recoverable accessor errors, a property with neither readable nor writable access
						// raises.
						if (vread == AccNever && vwrite == AccNever)
							throw new ContextError(cff.cffName.name + ": Unsupported property combination", cff.cffPos);
					}
					Var({read: vread, write: vwrite});
			}
			var isMethod = switch (cf.kind) {
				case Method(_): true;
				case _: false;
			};
			// Without native overload support, do not flag constructors as CfOverload; merging duplicate
			// constructors would create an unsupported shape. Record both errors without dropping the field.
			if (overloadPos != null) {
				if (ctx != null && ctx.platformConfig.supportsOverload) {
					TypeFunctions.addClassFieldFlag(cf, CfOverload);
				} else if (cf.name == "new") {
					if (ctx != null)
						ctx.addDiagnostic("Invalid modifier: overload on constructor", overloadPos);
					else
						throw new ContextError("Invalid modifier: overload on constructor", overloadPos);
				} else {
					TypeFunctions.addClassFieldFlag(cf, CfOverload);
					if (!TypeFunctions.hasClassFlag(c, CExtern) && !isExtern) {
						if (ctx != null)
							ctx.addDiagnostic("Invalid modifier: overload is only supported on extern functions", overloadPos);
						else
							throw new ContextError("Invalid modifier: overload is only supported on extern functions", overloadPos);
					}
				}
			}
			// A bare @:overload marks native overloading too, and the flag is set here as the field is
			// created,
			// so it is already in place when the duplicate check below runs. The rest of that metadata (the
			// function form, the monomorph check) needs the resolved type and is handled where that is
			// known.
			if (ctx != null && ctx.platformConfig.supportsOverload && isMethod)
				for (m in cf.meta)
					if (m.name == ":overload" && m.params.length == 0) {
						TypeFunctions.addClassFieldFlag(cf, CfOverload);
						break;
					}
			// abstract is not a constructor modifier, and dynamic cannot apply to an abstract member
			// method.
			if (abstractPos != null) {
				if (cf.name == "new")
					throw new ContextError("Invalid modifier: abstract on constructor", abstractPos);
				// CfAbstract makes the C++ method virtual with a default body; without it, calls can target a
				// null function field.
				if (cf.kind.match(Method(_)))
					TypeFunctions.addClassFieldFlag(cf, CfAbstract);
			}
			// @:java.default off the field's metadata into fctx.default, and turns that into the
			// CfDefault flag on the Java target. what puts the meta there: an interface method that
			// carries a Code attribute in the jar is a default method. Without the flag every
			// jar-loaded functional interface looks like it has several abstract methods, so registers
			// it and no closure ever implements it.
			if (TypeFunctions.hasMeta(":java.default", cf.meta)
				&& ctx != null
				&& ctx.platform == Java
				&& TypeFunctions.hasClassFlag(c, CExtern)
				&& TypeFunctions.hasClassFlag(c, CInterface))
				TypeFunctions.addClassFieldFlag(cf, CfDefault);
			if (TypeFunctions.hasClassFieldFlag(cf, CfImpl) && cf.kind.match(Method(MethDynamic)))
				throw new ContextError("Invalid modifier: dynamic on method of abstract", cff.cffPos);
			// Keep the first overload method as primary and prepend subsequent methods and their overloads.
			// Both primary and incoming methods must carry CfOverload.
			var dupTable = isStatic ? c.statics : c.fields;
			if (cf.name != "new" && TypeFunctions.hasClassFieldFlag(cf, CfOverload) && isMethod && dupTable.exists(cf.name)) {
				var mainf = dupTable.get(cf.name);
				// The existing overload must also be a method with the modifier; report both conflicts at that
				// existing field.
				if (ctx != null) {
					if (mainf.kind.match(Var(_)))
						ctx.addDiagnostic("Cannot declare a variable with same name as a method", mainf.pos);
					if (!TypeFunctions.hasClassFieldFlag(mainf, CfOverload))
						ctx.addDiagnostic("Overloaded methods must have 'overload' accessor", mainf.pos);
				}
				mainf.overloads = mainf.overloads.after(cf.overloads.after([cf]));
				continue;
			}
			// Report at most one invalid-modifier or unexpected-expression error per field. For interface
			// methods with bodies, the body error takes precedence.
			var hadFieldError = false;
			function fieldError(msg:String, ep:Position):Void {
				if (hadFieldError || ctx == null)
					return;
				hadFieldError = true;
				// Choose the field's first error here, but defer reporting until the class build creates it.
				ctx.deferFieldDiagnostic(c, msg, ep);
			}
			var isInterface = TypeFunctions.hasClassFlag(c, CInterface);
			var inlineAcc:Null<PlacedAccess> = null;
			var isMacroAcc = false;
			for (acc in cff.cffAccess)
				switch (acc.access) {
					case AInline:
						inlineAcc = acc;
					case AMacro:
						isMacroAcc = true;
					case _:
				}
			var bodyless = switch (cff.cffKind) {
				case FFun(fd): fd.fExpr == null;
				case _: true;
			};
			if (cff.cffName.name == "new" && isStatic) {
				fieldError("Invalid modifier: static on constructor", cff.cffPos);
				continue;
			}
			// Record an invalid constructor return type at the whole field, then drop the constructor; use
			// sites can also report that none exists.
			if (cff.cffName.name == "new") {
				var badRet = switch (cff.cffKind) {
					case FFun(fd) if (fd.fType != null):
						switch (fd.fType.ct) {
							case CTPath(tp) if (tp.tpackage.length == 0 && tp.tname == "Void"): false;
							case _: true;
						}
					case _: false;
				};
				if (badRet) {
					fieldError("A class constructor can't have a return type", cff.cffPos);
					continue;
				}
			}
			if (isInterface) {
				if (cff.cffName.name == "new" && !isStatic)
					throw new ContextError("An interface cannot have a constructor", cff.cffPos);
				if (!isStatic && cff.cffKind.match(FFun(_)) && !bodyless)
					fieldError("An interface method cannot have a body", cff.cffPos);
				if (inlineAcc != null)
					fieldError("Invalid modifier: inline on method of interface", cff.cffPos);
			}
			// Extern and interface bodies warn unless inline or macro. Require normally optional hints when
			// no body can infer their types; inline extern expressions are exempt.
			if (ctx != null) {
				var fieldIsExtern = false;
				for (acc in cff.cffAccess)
					if (acc.access == AExtern)
						fieldIsExtern = true;
				var trulyExtern = (TypeFunctions.hasClassFlag(c, CExtern) || fieldIsExtern) && inlineAcc == null;
				var needsHint = trulyExtern || isInterface;
				var coreApi = TypeFunctions.hasMeta(":coreApi", c.meta);
				var isFinalField = false;
				for (acc in cff.cffAccess)
					if (acc.access == AFinal)
						isFinalField = true;
				var isEnumAbstractMember = switch (c.kind) {
					case KAbstractImpl(ab): ab.isEnum;
					case _: false;
				};
				var isAbstractFn = false;
				for (acc in cff.cffAccess)
					if (acc.access == AAbstract)
						isAbstractFn = true;
				function requireHint(th:Null<TypeHint>, hp:Position):Void {
					if (th != null)
						return;
					if (needsHint)
						ctx.addDiagnostic("Type required for extern classes and interfaces", hp);
					else if (coreApi)
						ctx.addDiagnostic("Type required for core api classes", hp);
					else if (isAbstractFn)
						ctx.addDiagnostic("Type required for abstract functions", hp);
				}
				if (cff.cffName.name != "__init__")
					switch (cff.cffKind) {
						case FFun(fd):
							// Constructor returns are implicitly Void and need no hint.
							if (cff.cffName.name != "new")
								requireHint(fd.fType, cff.cffPos);
							for (fa in fd.fArgs)
								requireHint(fa.type, fa.name.pos);
						// Missing variable hints and initializers report at the name before extern checks. Bare
						// enum-abstract variables are exempt because the abstract supplies their type and value.
						case FVar(th, e) if (th == null && e == null && isEnumAbstractMember):
							// Leave uninitialized finals to their earlier-priority check in the later phase.
						case FVar(th, e) if (th == null && e == null && isFinalField):
							// Report a missing inline initializer before checking its type hint, at the whole field.
						case FVar(_, null) if (inlineAcc != null):
							fieldError("Inline variable must be initialized", cff.cffPos);
						case FVar(th, e) if (th == null && e == null):
							fieldError("Variable requires type-hint or initialization", cff.cffName.pos);
						case FProp(_, _, th, e) if (th == null && e == null):
							throw new ContextError("Property requires type-hint or initialization", cff.cffPos);
						// Initializers infer their types, a property's too: only functions require explicit hints
						// here.
						case FVar(_, _) | FProp(_, _, _, _):
					}
			}
			// Handle __init__ separately from ordinary extern-expression warnings.
			if (ctx != null
				&& !bodyless
				&& inlineAcc == null
				&& !isMacroAcc
				&& cff.cffName.name != "__init__" // Include a field's own extern modifier and the AExtern added to @:multiType constructors.
				&& (isInterface
					|| TypeFunctions.hasClassFlag(c, CExtern)
					|| [for (acc in cff.cffAccess) if (acc.access == AExtern) true].length > 0))
				// Queue the extern-expression warning after the method's interface-body diagnostic.
				ctx.deferFieldWarning(c, hxc.core.WarningList.Warning.WExternWithExpr, [], "Extern non-inline function may not have an expression", cff.cffPos);
			// Static interface fields warn before this error; instance interface fields report their body
			// error before warning.
			if (isInterface
				&& isStatic
				&& cff.cffName.name != "__init__"
				&& !TypeFunctions.hasClassFlag(c, CExtern)
				&& !TypeFunctions.hasMeta(":libType", c.meta))
				throw new ContextError("You can only declare static fields in extern interfaces", cff.cffPos);
			// Inline variables must be static because their values are substituted without an instance.
			if (inlineAcc != null && !isStatic && cff.cffKind.match(FVar(_, _)))
				fieldError("Invalid modifier: inline on non-static variable", cff.cffPos);
			// Check final static methods during class build after heritage resolves; failed heritage must
			// suppress field-modifier diagnostics. Method-only modifiers also reject variables and
			// properties, except inline variables.
			if (ctx != null && !TypeFunctions.hasClassFlag(c, CExtern))
				for (acc in cff.cffAccess) {
					var bad = switch [acc.access, cff.cffKind] {
						case [APublic | APrivate | AStatic | AFinal | AExtern, _]: null;
						case [ADynamic | AOverride | AMacro | AInline | AAbstract | AOverload, FFun(_)]: null;
						case [AInline, FVar(_, _)]: null;
						case [a, FVar(_, _)]: {name: accessName(a), kind: "variable"};
						case [a, FProp(_, _, _, _)]: {name: accessName(a), kind: "property"};
						case _: null;
					};
					if (bad != null)
						ctx.addDiagnostic("Invalid accessor '" + bad.name + "' for " + bad.kind + " " + cff.cffName.name, acc.pos);
				}
			// Check static/instance collisions during class build after heritage resolves; statics also
			// check inherited instance fields. Constructors, __init__, externs and native classes are
			// exempt. Duplicate checks exclude merged method overloads and declaration-only abstract
			// entries, and run before registration.
			var declOnly = isAbsImplDeclOnly(ctx, c, cff);
			if (ctx != null && cf.name != "new" && dupTable.exists(cf.name) && !declOnlyCfs.exists(dupTable.get(cf.name))) {
				var kindPath = switch (c.kind) {
					case KAbstractImpl(a): {kind: "abstract", path: a.path};
					case KModuleFields(mm): {kind: "module", path: mm.path};
					case _: {kind: "class", path: c.path};
				};
				// Drop duplicate declarations during registration but defer their diagnostics until class
				// build.
				ctx.deferFieldDiagnostic(c,
					"Duplicate " + kindPath.kind + " field declaration : " + hxc.core.Globals.sTypePath(kindPath.path) + "." + cf.name, cf.namePos);
				ctx.droppedFieldDecls.set(cff, true);
				continue;
			}
			if (isStatic && cf.name == "__init__") {
				// Duplicate __init__ declarations report during class build as class-field duplicates; neither
				// enters the field table.
				if (c.initField != null) {
					if (ctx != null) {
						ctx.deferFieldDiagnostic(c, "Duplicate class field declaration : " + hxc.core.Globals.sTypePath(c.path) + "." + cf.name, cf.namePos);
						ctx.droppedFieldDecls.set(cff, true);
					}
					continue;
				}
				c.initField = cf;
			} else if (addAsStatic) {
				c.statics.set(cf.name, cf);
				c.orderedStatics.push(cf);
				if (declOnly)
					declOnlyCfs.set(cf, true);
			} else if (cf.name == "new") {
				// Every constructor declared over the final constructor of a non-extern superclass is
				// reported (as a printed error), once heritage is known.
				if (ctx != null) {
					var ctorField = cf;
					ctx.deferFieldCheck(c, function() {
						var sup = c.superClass;
						if (sup != null
							&& sup.c.constructor != null
							&& !TypeFunctions.hasClassFlag(sup.c, CExtern)
							&& TypeFunctions.hasClassFieldFlag(sup.c.constructor, CfFinal))
							ctx.addPrintedError("Cannot override final constructor", ctorField.pos);
					});
				}
				// A second constructor merges onto the first only where the target does native overload
				// resolution and both carry the flag; otherwise it is reported and the first one stands.
				if (!ctorRegistered || c.constructor == null) {
					c.constructor = cf;
					ctorRegistered = true;
				} else if (ctx != null && ctx.platformConfig.supportsOverload) {
					if (TypeFunctions.hasClassFieldFlag(cf, CfOverload) && TypeFunctions.hasClassFieldFlag(c.constructor, CfOverload))
						c.constructor.overloads = c.constructor.overloads.after([cf]);
					else if (ctx != null)
						ctx.deferFieldDiagnostic(c, "If using overloaded constructors, all constructors must be declared with 'overload'",
							TypeFunctions.hasClassFieldFlag(cf, CfOverload) ? c.constructor.pos : cf.pos);
				} else if (ctx != null) {
					// This is reported inside the class BUILD, so it waits for heritage like the `Duplicate
					// ... field declaration` verdict below it does, and a module abandoned by an earlier
					// failure (a missing import) never prints it.
					ctx.deferFieldDiagnostic(c, "Duplicate constructor", cff.cffPos);
				}
			} else {
				c.fields.set(cf.name, cf);
				c.orderedFields.push(cf);
			}
		}
	}

	static function accessName(a:Access):String {
		return switch (a) {
			case APublic: "public";
			case APrivate: "private";
			case AStatic: "static";
			case AOverride: "override";
			case ADynamic: "dynamic";
			case AInline: "inline";
			case AMacro: "macro";
			case AFinal: "final";
			case AExtern: "extern";
			case AAbstract: "abstract";
			case AOverload: "overload";
		};
	}

	// The accessor field the identifier names answers through the field display, as the class's own (Self),
	// static or member as the property is.
	static function delayAccessorDisplay(ctx:Context, c:TClass, name:String, p:Position, isStatic:Bool):Void {
		if (ctx == null)
			return;
		ctx.delay(Context.PConnectField, function() {
			var cf = isStatic ? c.statics.get(name) : c.fields.get(name);
			if (cf == null)
				return;
			hxc.typing.Typer.displayField(hxc.core.CompletionItem.ClassFieldOrigin.Self(TClassDecl(c)),
				isStatic ? hxc.core.Type.ClassFieldScope.CFSStatic : hxc.core.Type.ClassFieldScope.CFSMember, cf, p);
		});
	}

	// Map an `FProp` accessor identifier to a VarAccess. `isRead` selects the read-side vs write-side
	// defaults (only `get`/`set` differ: a custom `get`/`set` means "call `get_<name>`/`set_<name>`" =
	// AccCall). An unrecognized accessor (a custom method name) is no longer supported in Haxe -> AccCall.
	// The accessor identifiers each side accepts: `get` reads and `set` writes, so naming the wrong one is
	// as unsupported as inventing a name.
	static function knownPropAccess(id:String, isRead:Bool):Bool {
		return switch (id) {
			case "null" | "never" | "dynamic" | "default": true;
			case "get": isRead;
			case "set": !isRead;
			case _: false;
		};
	}

	static function propAccess(id:String, isRead:Bool):VarAccess {
		return switch (id) {
			case "null": AccNo;
			case "never": AccNever;
			case "dynamic": AccCall;
			case "default": AccNormal;
			case "get" if (isRead): AccCall;
			case "set" if (!isRead): AccCall;
			case _: AccCall;
		};
	}

	/** Inline equivalent: a private typedef `Enum<pack.Name>` whose type is a fresh mono. */
	static function enumModuleType(m:ModuleDef, path:Path, p:Position):TDef {
		var tpath:Path = {pack: [], name: "Enum<" + Context.sTypePath(path) + ">"};
		var t = TypeFunctions.mkTypedef(m, tpath, p, Position.nullPos, TypeFunctions.mkMono());
		t.isPrivate = true;
		return t;
	}

	// A type name belongs to one module per compilation. hxc reuses the macro context, so each entry
	// carries the epoch that made it and only the current one can be a redefinition. Clearing the map
	// instead would break @:generic instantiation, which looks modules up through it and needs the
	// entries the reused context still refers to. Reported at the module's position - for
	// Context.defineModule its first definition's.
	static function checkModuleTypes(ctx:Context, m:ModuleDef, mt:ModuleType, ?pos:Position):Void {
		if (pos == null)
			pos = Position.nullPos;
		var key = Context.pathKey(TypeFunctions.tPath(mt));
		var prev = ctx.typeToModule.get(key);
		if (prev == null || ctx.typeToModuleEpoch.get(key) != ctx.compilationEpoch)
			return;
		// There is no same-module exemption: `Context.defineType` of a name already defined this
		// compilation - the same module path included - is "Type name X is redefined from module X
		// (<sign>)". The lookup below reads the module the name was registered by, so the caller
		// registers after this check.
		var mPrev = ctx.moduleLut.get(Context.pathKey(prev));
		var hex1 = m.extra != null && m.extra.sign != null ? m.extra.sign : "";
		var hex2 = mPrev != null && mPrev.extra != null && mPrev.extra.sign != null ? mPrev.extra.sign : "";
		if (Context.pathKey(prev) != Context.pathKey(m.path)
			&& Context.sTypePath(prev).toLowerCase() == Context.sTypePath(m.path).toLowerCase())
			throw new ContextError("Module " + Context.sTypePath(prev) + " is loaded with a different case than " + Context.sTypePath(m.path), pos);
		var s = hex1 == hex2 ? hex1 : "was " + hex2 + ", is " + hex1;
		throw new ContextError("Type name " + Context.sTypePath(TypeFunctions.tPath(mt)) + " is redefined from module " + Context.sTypePath(prev) + " (" + s
			+ ")", pos);
	}

	static function addModule(ctx:Context, m:ModuleDef, ?pos:Position):Void {
		// The names are checked against what the tables hold before this module replaces it.
		for (mt in m.types)
			checkModuleTypes(ctx, m, mt, pos);
		ctx.moduleLut.set(Context.pathKey(m.path), m);
		ctx.modules.push(m);
		for (mt in m.types) {
			ctx.types.push(mt);
			ctx.typeToModule.set(Context.pathKey(TypeFunctions.tPath(mt)), m.path);
			ctx.typeToModuleEpoch.set(Context.pathKey(TypeFunctions.tPath(mt)), ctx.compilationEpoch);
		}
	}

	// A cache-reused module registers with the current compilation exactly like a freshly typed one (the
	// module lookup table + com.modules/types).
	public static function registerReusedModule(ctx:Context, m:ModuleDef):Void {
		addModule(ctx, m);
	}

	static function handleImportHx(ctx:Context, m:ModuleDef, decls:Array<TypeDecl>, ?p:Position):Array<TypeDecl> {
		if (p == null)
			p = Position.nullPos;
		// The file's path parts, module name dropped, innermost first: one import.hx per package level and
		// one more, while there are directories left.
		var file = m.extra.file == null ? "" : m.extra.file;
		var parts = file.length > 3
			&& file.substr(file.length - 3) == ".hx" ? StringTools.replace(file.substr(0, file.length - 3), "\\", "/")
				.split("/") : (file == "" ? [] : file.split("."));
		parts.reverse();
		var pathSplit = parts.length == 0 ? [] : parts.slice(1);
		var sep = Sys.systemName() == "Windows" ? "\\" : "/";
		function join(l:Array<String>):String {
			var r = l.copy();
			r.reverse();
			r.push("import.hx");
			return r.join(sep);
		}
		var candidates:Array<String> = [];
		var pi = 0;
		for (_ in 0...m.path.pack.length) {
			if (pi >= pathSplit.length)
				break;
			candidates.push(join(pathSplit.slice(pi)));
			pi++;
		}
		if (pi >= m.path.pack.length)
			candidates.push(join(pathSplit.slice(pi)));
		// makeImportModule: the parsed declarations go to the parser cache and a module named by the file
		// path itself registers for the file.
		function makeImportModule(path:String, r:Array<TypeDecl>):ModuleDef {
			ctx.parserCache.set(path, r);
			var mi = makeModule(ctx, {pack: [], name: path}, path);
			mi.extra.kind = MImport;
			addModule(ctx, mi, p);
			return mi;
		}
		var acc = decls;
		for (candidate in candidates) {
			var path = hxc.core.PathKey.fullPath(candidate);
			var r = ctx.parserCache.get(path);
			var mimport = r == null ? null : ctx.moduleLut.get(Context.pathKey({pack: [], name: path}));
			if (r != null && mimport != null) {
				// A file met before is not read again; one that exists makes the module depend on it.
				if (mimport.extra.kind != MFake)
					addDependency(m, mimport);
			} else if (FileSystem.exists(candidate) && !FileSystem.isDirectory(candidate)) {
				// Read like any module: a display request's unsaved import.hx is what applies, not the copy
				// on disk.
				var pkg = parseModuleFile(ctx, moduleFileContent(ctx, path), path);
				for (decl in pkg.decls)
					switch (decl.decl) {
						case EImport(_) | EUsing(_):
						case _:
							throw new TypingError("Only import and using is allowed in import.hx files", decl.pos);
					}
				r = pkg.decls;
				addDependency(m, makeImportModule(path, r));
			} else {
				// An empty entry, so the file system is not asked again.
				r = [];
				makeImportModule(path, r).extra.kind = MFake;
			}
			acc = r.concat(acc);
		}
		return acc;
	}

	// Every class's build is queued as its declaration is reached, an abstract's implementation included
	// (it is declared right after the abstract).
	static function queueClassBuilds(ctx:Context, decls:Array<ModuleType>):Void {
		for (mt in decls)
			switch (mt) {
				case TClassDecl(c):
					hxc.typing.TypeFields.queueClassBuild(ctx, c);
				case _:
			}
	}

	// Make module, register, build types.
	// The module types in a context of its own at PBuildModule, so a load its imports make does not flush;
	// only the load that asked for the module, back in its own context, does.
	static function typeModule(ctx:Context, mpath:Path, file:String, tdecls:Array<TypeDecl>, ?p:Position):ModuleDef {
		var savedPass = ctx.currentPass;
		ctx.currentPass = Context.PBuildModule;
		var m = try typeModuleInner(ctx, mpath, file, tdecls, p) catch (e:Dynamic) {
			ctx.currentPass = savedPass;
			throw e;
		};
		ctx.currentPass = savedPass;
		return m;
	}

	static function typeModuleInner(ctx:Context, mpath:Path, file:String, tdecls:Array<TypeDecl>, ?p:Position):ModuleDef {
		var m = makeModule(ctx, mpath, file);
		// Here, before createModuleTypes. We add types after building.
		createModuleTypes(ctx, m, handleImportHx(ctx, m, tdecls), false, false, true);
		m.hxcGlobalMetaPending = m.types.copy();
		addModule(ctx, m, p);
		// Every module depends on StdTypes, and loading the core type String loads String (and through it
		// Array) and records the dependency, before the imports are reached. The std module is still the
		// null module while StdTypes itself types, so it does neither.
		var std = ctx.moduleLut.get(Context.pathKey({pack: [], name: "StdTypes"}));
		if (std != null && std != m) {
			addDependency(m, std);
			var old = ctx.currentModule;
			ctx.currentModule = m;
			try
				hxc.typing.Typeload.loadCoreType(ctx, "String")
			catch (e:Dynamic) {
				ctx.currentModule = old;
				throw e;
			}
			ctx.currentModule = old;
		}
		// The type parameters are typed here, after the module's types and before any import, so is where
		// one under the cursor answers.
		var tpd = typeParamDisplay;
		if (tpd != null) {
			typeParamDisplay = null;
			// A type's parameters are assigned only once they are typed, and the declarations are walked in
			// order: when one raises, its own type and every later one have none yet.
			function setParams(mt:ModuleType, ps:TypeParams):Void {
				switch (mt) {
					case TClassDecl(c):
						c.params = ps;
					case TEnumDecl(e):
						e.params = ps;
					case TTypeDecl(t):
						t.params = ps;
					case TAbstractDecl(a):
						a.params = ps;
				}
			}
			var cleared:Array<{mt:ModuleType, ps:TypeParams}> = [];
			for (mt in m.types) {
				var inf = TypeFunctions.tInfos(mt);
				if (cleared.length == 0 && Context.pathKey(inf.path) != Context.pathKey(tpd.owner))
					continue;
				cleared.push({mt: mt, ps: inf.params});
				setParams(mt, []);
			}
			// ...and it runs before module typing has reached any import.
			var imps = ctx.moduleImports.get(Context.pathKey(m.path));
			var oldAt = imps == null ? -1 : imps.pathDisplayAt;
			if (imps != null)
				imps.pathDisplayAt = 0;
			function restore():Void {
				for (x in cleared)
					setParams(x.mt, x.ps);
				if (imps != null)
					imps.pathDisplayAt = oldAt;
			}
			var old = ctx.currentModule;
			ctx.currentModule = m;
			hxc.typing.TypeResolve.moduleLevelRaise++;
			try
				hxc.typing.Typeload.displayTypeInScope(ctx, tpd.t, tpd.p, tpd.scope)
			catch (e:Dynamic) {
				hxc.typing.TypeResolve.moduleLevelRaise--;
				ctx.currentModule = old;
				restore();
				throw e;
			}
			hxc.typing.TypeResolve.moduleLevelRaise--;
			ctx.currentModule = old;
			restore();
		}
		// Add the module, then initialize each declaration's type - which is where each imported module
		// loads. Registering first is what stops a pair of mutually importing modules from recursing.
		hxc.filters.ImportCheck.loadModuleImports(ctx, m);
		// An import can only precede the declarations (grammar), so every imported module has loaded -
		// queueing its classes - before this module's first class is reached. The bucket drains LIFO, so
		// the importer's classes build first and type last. The declarations then initialize IN order,
		// here at the load - a class queues its build, a typedef, enum or abstract initialises on the
		// spot (a typedef loads its target).
		hxc.typing.TypeResolve.resolveModule(ctx, m);
		// Whatever the resolution did not reach still gets its global metadata before the builds.
		applyPendingGlobalMeta(ctx, m, null);
		queueClassBuilds(ctx, m.types);
		ctx.delay(Context.PConnectField, function() ctx.contextInitRun(m));
		return m;
	}

	// The file a macro-created module is attributed to: the defining module's, falling back to
	// the one being typed. Only a module with no file at all keeps the placeholder.
	static function macroDefFile(ctx:Context, mdep:Null<ModuleDef>):String {
		var src = mdep != null ? mdep : ctx.currentModule;
		if (src == null || src.extra == null)
			return "<macro>";
		var f = src.extra.file;
		return (f == null || f == "") ? "<macro>" : f;
	}

	/** Register a macro-created type definition (`Context.defineType`) as a fake module. */
	public static function defineTypeDecl(ctx:Context, mpath:Path, decl:TypeDef, pos:Position, ?mdep:ModuleDef):ModuleDef {
		// A definition types against the file of the module named by the moduleDependency argument, or of
		// the CALLING module when there is none. That file is what the server's file check then watches, so
		// the fake module goes dirty when its definer is edited. A placeholder name cannot be stat-ed, and
		// hxcpp reports a failed stat as mtime 0 rather than raising, so it would compare equal to the 0
		// recorded at creation and the module would read as reusable on every request forever.
		var m = typeModule(ctx, mpath, macroDefFile(ctx, mdep), [{decl: decl, pos: pos}]);
		// The path check applies to Context.defineType too.
		checkModulePath(ctx, mpath, pos);
		m.extra.kind = MFake;
		if (debugTnf)
			Sys.println("[tnf] CLEAR " + (ctx.isMacro ? "macro" : "host") + " define");
		ctx.moduleNonexistentLut.clear(); // Clear the host and macro worlds' shared memo in place.
		return m;
	}

	/** Add macro-created declarations to an existing module without replacing its types. */
	public static function addTypeDeclsToModule(ctx:Context, m:ModuleDef, types:Array<TypeDecl>, imports:Array<Import>, usings:Array<PlacedTypePath>,
			pos:Position):Array<ModuleType> {
		var decls:Array<TypeDecl> = [];
		for (imp in imports)
			decls.push({decl: EImport(imp), pos: pos});
		for (u in usings) {
			var names = u.path.tpackage.concat([u.path.tname]);
			if (u.path.tsub != null)
				names.push(u.path.tsub);
			decls.push({decl: EUsing([
				for (n in names) ({
					name:n, pos:u.pos
				} : PlacedName)
			]), pos: u.pos});
		}
		decls = decls.concat(types);
		var old = m.types;
		var key = Context.pathKey(m.path);
		var prevImports = ctx.moduleImports.get(key);
		createModuleTypes(ctx, m, handleImportHx(ctx, m, decls));
		if (prevImports != null) {
			var newImports = ctx.moduleImports.get(key);
			if (newImports != null && newImports != prevImports) {
				for (k in newImports.names.keys())
					prevImports.names.set(k, newImports.names.get(k));
				for (o in newImports.order)
					prevImports.order.push(o);
				for (w in newImports.wildcards)
					prevImports.wildcards.push(w);
				for (u in newImports.usings)
					prevImports.usings.push(u);
				for (k in newImports.globals.keys())
					prevImports.globals.set(k, newImports.globals.get(k));
				for (ri in newImports.rawImports)
					prevImports.rawImports.push(ri);
				for (ru in newImports.rawUsings)
					prevImports.rawUsings.push(ru);
				for (uc in newImports.usingClasses)
					prevImports.usingClasses.push(uc);
				for (ip in newImports.importPositions)
					prevImports.importPositions.push(ip);
				ctx.moduleImports.set(key, prevImports);
			} else if (newImports == null) {
				ctx.moduleImports.set(key, prevImports);
			}
		}
		var added = m.types;
		m.types = old.concat(added);
		for (mt in added) {
			ctx.types.push(mt);
			checkModuleTypes(ctx, m, mt, pos);
			ctx.typeToModule.set(Context.pathKey(TypeFunctions.tPath(mt)), m.path);
			ctx.typeToModuleEpoch.set(Context.pathKey(TypeFunctions.tPath(mt)), ctx.compilationEpoch);
		}
		return added;
	}

	/** Register a macro-created module (`Context.defineModule`) from decoded AST declarations. */
	public static function defineModuleDecls(ctx:Context, mpath:Path, types:Array<TypeDecl>, imports:Array<Import>, usings:Array<PlacedTypePath>,
			pos:Position, ?mdep:ModuleDef):ModuleDef {
		var decls:Array<TypeDecl> = [];
		for (imp in imports)
			decls.push({decl: EImport(imp), pos: pos});
		for (u in usings) {
			var names = u.path.tpackage.concat([u.path.tname]);
			if (u.path.tsub != null)
				names.push(u.path.tsub);
			decls.push({decl: EUsing([
				for (n in names) ({
					name:n, pos:u.pos
				} : PlacedName)
			]), pos: u.pos});
		}
		decls = decls.concat(types);
		// Use the calling module's file, as defineTypeDecl does.
		var m = typeModule(ctx, mpath, macroDefFile(ctx, mdep), decls);
		// The path check reports at the first decoded type's position.
		checkModulePath(ctx, mpath, types.length > 0 ? types[0].pos : pos);
		m.extra.kind = MFake;
		if (debugTnf)
			Sys.println("[tnf] CLEAR " + (ctx.isMacro ? "macro" : "host") + " define");
		ctx.moduleNonexistentLut.clear(); // Clear the host and macro worlds' shared memo in place.
		return m;
	}

	// A created module validates its name after its declarations type.
	static function checkModulePath(ctx:Context, mpath:Path, p:Position):Void {
		var name = mpath.name;
		var full = hxc.core.StringHelper.sEscape(mpath.pack.length == 0 ? name : mpath.pack.join(".") + "." + name);
		var prepend = "Module \"" + full + "\" does not have a valid name. ";
		if (name.length == 0)
			ctx.addDiagnostic(prepend + "Module name must not be empty.", p);
		else if (hxc.ast.Ast.isLowerIdent(name))
			ctx.addDiagnostic(prepend + "Module name should start with an uppercase letter: \"" + name + "\"", p);
		else if (StringTools.startsWith(name, "$"))
			ctx.addDiagnostic(prepend + "Module names starting with a dollar are not allowed: \"" + name + "\"", p);
		else if (!isValidIdentName(name))
			ctx.addDiagnostic(prepend + "\"" + hxc.core.StringHelper.sEscape(name) + "\" is not a valid module name.", p);
		// Each package part validates; the first failure reports as a pair.
		for (part in mpath.pack) {
			var err = packagePartError(part);
			if (err != null) {
				ctx.addDiagnostic("\"" + hxc.core.StringHelper.sEscape(mpath.pack.join(".")) + "\" is not a valid package name:", p);
				ctx.addDiagnostic(err, p);
				break;
			}
		}
	}

	// The package name check, invalid characters included.
	static function packagePartError(x:String):Null<String> {
		if (x.length == 0)
			return "Package name must not be empty";
		var c0 = x.charCodeAt(0);
		if ((c0 < "a".code || c0 > "z".code) && c0 != "_".code)
			return "Package name must start with a lowercase letter";
		for (i in 1...x.length) {
			var c = x.charCodeAt(i);
			var ok = (c >= "A".code && c <= "Z".code) || (c >= "a".code && c <= "z".code) || (c >= "0".code && c <= "9".code) || c == "_".code || c == ".".code;
			if (!ok)
				return "Invalid character: " + hxc.core.StringHelper.sEscape(x.charAt(i));
		}
		return null;
	}

	// Identifier validity by character shape only; keyword names cannot reach a module path.
	static function isValidIdentName(s:String):Bool {
		if (s.length == 0)
			return false;
		inline function isAlphaUnderscore(c:Int)
			return (c >= "a".code && c <= "z".code) || (c >= "A".code && c <= "Z".code) || c == "_".code;
		if (!isAlphaUnderscore(s.charCodeAt(0)))
			return false;
		for (i in 1...s.length) {
			var c = s.charCodeAt(i);
			if (!isAlphaUnderscore(c) && !(c >= "0".code && c <= "9".code))
				return false;
		}
		return true;
	}

	// Read these environment switches once; module and dependency checks use them repeatedly.
	static var traceDeps:Bool = Sys.getEnv("HXC_TRACE_DEPS") != null;
	static var debugTnf:Bool = Sys.getEnv("HXC_DEBUG_TNF") != null;

	/**
	 * Return the already-loaded module, else find its source on the class path, parse it, and register
	 * all its declarations. Raises
	 * `ContextError(ModuleNotFound)` when no source file exists.
	 */
	// Record mdep in m's deps (self and null-module loads record nothing).
	// The null module, the host typer's module, records none.
	public static function addDependency(m:Null<ModuleDef>, mdep:ModuleDef):Void {
		if (m == null || m == TypeFunctions.nullModule || m == mdep)
			return;
		if (traceDeps)
			Sys.println("[dep] " + m.path.pack.concat([m.path.name]).join(".") + " -> " + mdep.path.pack.concat([mdep.path.name]).join("."));
		m.extra.deps.set(mdep.id, mdep);
		// Adding a dependency also clears the POST-PROCESSING mark: a module whose dependency set changed
		// runs the filters again, which retakes its class state snapshot - so a @:generic specialization
		// another module adds to it is IN that snapshot. hxc's own resolve gate is deliberately left alone;
		// clearing it mid-typing re-derives signatures the bodies have already bound.
		m.extra.processed = 0;
	}

	// While a module is retyped, only modules already cached may load.
	public static var loadOnlyCachedModules:Bool = false;

	// Null for "no such module": the not-found exits return null rather than raising, since almost every
	// miss comes from the unqualified-resolution walk probing package prefixes that do not exist. Genuine
	// errors (parse failures, duplicate declarations) still raise from inside typeModule and propagate
	// unchanged.
	// Parse a file through the parse hook, which a compilation server answers from its parser cache. A file
	// that does not parse is ParseError, no declarations.
	static function parseHook(ctx:Context, file:String, p:Position):Array<hxc.ast.Ast.TypeDecl> {
		var cached = hxc.context.ServerCache.cachedParse(ctx, file);
		if (cached != null)
			return cached;
		var src = try moduleFileContent(ctx, file) catch (_:Dynamic) throw new ContextError("Could not open " + file, p);
		var pkg = try parseModuleFile(ctx, src, file, false) catch (_:hxc.parser.ParserError) return [] catch (_:hxc.parser.LexerError) return [];
		hxc.context.ServerCache.cacheParsedFile(ctx, file, pkg.pack, pkg.decls);
		return pkg.decls;
	}

	// The class-path exploration's parse: the file the module path resolves to, parsed through the
	// parse hook - which keeps it in a server's cache - and the package that file declares. Null when
	// it does not parse.
	public static function parseForExploration(ctx:Context, m:Path):Null<{file:String, pack:Array<String>}> {
		var file = resolveModuleFile(ctx, m, Position.nullPos);
		parseHook(ctx, file, Position.nullPos);
		var full = hxc.core.PathKey.fullPath(file);
		var cf = hxc.context.DisplayJson.cache.getContext(ctx.defines.getSignature()).files.get(hxc.core.PathKey.fileKey(full));
		return cf == null ? null : {file: full, pack: cf.pack};
	}

	// The first type declared (imports and usings skipped) and its metadata.
	static function hasNoPackageRestrict(decls:Array<hxc.ast.Ast.TypeDecl>):Bool {
		for (d in decls) {
			var meta:hxc.ast.Ast.Metadata = switch (d.decl) {
				case EClass(def): def.dMeta;
				case EEnum(def): def.dMeta;
				case EAbstract(def): def.dMeta;
				case ETypedef(def): def.dMeta;
				case EStatic(def): def.dMeta;
				case EImport(_) | EUsing(_): continue;
			};
			for (mm in meta)
				if (mm.name == ":noPackageRestrict")
					return true;
			return false;
		}
		return false;
	}

	static function addForbidReference(fp:hxc.core.TypingError.ForbidPackage, p:Position):Void {
		if (p != null && !(p.file == Position.nullPos.file && p.min < 0 && p.max < 0))
			fp.addReference(p);
	}

	public static function loadModule(ctx:Context, m:Path, p:Position):ModuleDef {
		var r = loadModuleOpt(ctx, m, p);
		if (r == null)
			throw new ContextError("Type not found : " + Context.sTypePath(m), p, ModuleNotFound(m));
		return r;
	}

	// An import's module loads when the importing module's context initializes, and what it brings is bound
	// there. hxc reaches those through the module again when an identifier resolves, which is not a module
	// load and must not flush.
	public static function loadImportedModule(ctx:Context, m:Path, p:Position):ModuleDef {
		var r = loadModuleOptInner(ctx, m, p);
		if (r == null)
			throw new ContextError("Type not found : " + Context.sTypePath(m), p, ModuleNotFound(m));
		return r;
	}

	// A type an import names, read back the same way: by its module's path, as the import loaded it.
	public static function importedTypeDef(ctx:Context, path:Path, p:Position, ?sub:String):ModuleType {
		var m = loadImportedModule(ctx, path, p);
		return findTypeInModule(ctx, m, sub != null ? sub : path.name, p);
	}

	// A load made while a field body types flushes the passes up to PConnectField, so what it loaded builds
	// right there and its bodies are the next to type.
	public static function loadModuleOpt(ctx:Context, m:Path, p:Position):Null<ModuleDef> {
		var r = loadModuleOptInner(ctx, m, p);
		if (r != null && ctx.currentPass == Context.PTypeField) {
			// The delays run with their own contexts; the loader's current module is its own.
			var savedModule = ctx.currentModule;
			ctx.flushPass(Context.PConnectField);
			ctx.currentModule = savedModule;
		}
		return r;
	}

	static function loadModuleOptInner(ctx:Context, m:Path, p:Position):Null<ModuleDef> {
		var key = Context.pathKey(m);
		var existing = ctx.moduleLut.get(key);
		// Every module load records the loaded module as a dependency of the requesting module.
		if (existing != null) {
			if (ctx.isMacro && hxc.context.ServerCache.enabled)
				hxc.context.ServerCache.markMacroModuleReused(ctx, existing);
			addDependency(ctx.currentModule, existing);
			return existing;
		}
		// While a compilation server request runs, a cache-valid module is reused instead of parsed.
		if (hxc.context.ServerCache.enabled) {
			var cached = hxc.context.ServerCache.typeModule(ctx, m, p);
			if (cached != null) {
				addDependency(ctx.currentModule, cached);
				return cached;
			}
		}
		// While a module is being RETYPED nothing new may be loaded - a path that is not already cached is
		// what tells the retyper its signature depends on something the compilation no longer has (Could
		// not load).
		if (loadOnlyCachedModules)
			return null;
		if (ctx.moduleNonexistentLut.exists(key)) {
			if (debugTnf)
				Sys.println("[tnf] memo-hit "
					+ (ctx.isMacro ? "macro" : "host")
					+ " "
					+ key
					+ " n="
					+ Lambda.count(ctx.moduleNonexistentLut)
					+ " from="
					+ (ctx.currentModule == null ? "null" : hxc.core.Globals.sTypePath(ctx.currentModule.path)));
			return null;
		}

		var file:String;
		var externDecls:Null<Array<hxc.ast.Ast.TypeDecl>> = null;
		try {
			file = resolveModuleFile(ctx, m, p);
		} catch (e:ContextError) {
			// Nothing to parse, so the extern-type loaders get a turn. The first one that answers names the
			// module's file; only an exhausted list is not-found.
			file = null;
			if (debugTnf)
				Sys.println("[tnf] miss "
					+ (ctx.isMacro ? "macro" : "host")
					+ " "
					+ key
					+ " hooks="
					+ ctx.loadExternType.length
					+ " n="
					+ Lambda.count(ctx.moduleNonexistentLut)
					+ " from="
					+ (ctx.currentModule == null ? "null" : hxc.core.Globals.sTypePath(ctx.currentModule.path)));
			for (h in ctx.loadExternType) {
				var r = h.load(m, p);
				if (r != null) {
					file = h.name;
					externDecls = r;
					break;
				}
			}
			if (externDecls == null) {
				ctx.moduleNonexistentLut.set(key, true);
				return null;
			}
		}

		// The decls the loader produced are typed as an extern module.
		if (externDecls != null) {
			var requester0 = ctx.currentModule;
			var loaded0 = try typeModule(ctx, m, file, externDecls, p) catch (fp:hxc.core.TypingError.ForbidPackage) {
				addForbidReference(fp, p);
				throw fp;
			};
			loaded0.extra.kind = MExtern;
			addDependency(requester0, loaded0);
			return loaded0;
		}

		// A module whose first package segment another platform owns (the package rules) is parsed through
		// the parse hook just to read its first type's metadata - before, and apart from, the parse that
		// loads it - and refused unless that carries @:noPackageRestrict; in the macro world the platform
		// named is "macro".
		if (m.pack.length > 0 && ctx.forbiddenPackages.exists(m.pack[0]) && !hasNoPackageRestrict(parseHook(ctx, file, p)))
			throw new hxc.core.TypingError.ForbidPackage(m.pack[0], m, p, ctx.isMacro ? "macro" : hxc.core.Globals.platformName(ctx.platform));
		// The file resolved, but opening it failed - a directory named like a module, an unreadable file.
		// Not a missing type.
		// Parsing runs through the parse hook, which a compilation server answers from its parser cache
		// while the file keeps its stamp - so a file read under one request's display mode is not read
		// again under another's. The display file is parsed afresh: hxc has no cached display module to
		// answer from. Every file a request names in fileContents is a display file too.
		var isDisplayFile = hxc.parser.Parser.matchesDisplayFile(file)
			|| Lambda.exists(ctx.fileContents, fc -> hxc.core.PathKey.same(fc.file, file));
		var cachedPkg = isDisplayFile ? null : hxc.context.ServerCache.cachedFile(ctx, file);
		var pkg:Package;
		if (cachedPkg != null)
			pkg = {pack: cachedPkg.pack, decls: cachedPkg.decls};
		else {
			var src = try moduleFileContent(ctx, file) catch (_:Dynamic) throw new ContextError("Could not open " + file, p);
			pkg = parseModuleFile(ctx, src, file, false);
			reportDisplayParseError(ctx, file);
			hxc.parser.Parser.runPendingPdi();
			hxc.context.ServerCache.cacheParsedFile(ctx, file, pkg.pack, pkg.decls);
		}
		// Checks the declared `package` matches the requested pack - the remapped one .
		var remap = ctx.remapPath(m).pack;
		if (!sameArray(pkg.pack, remap)) {
			// TWO messages, chosen by whether the module was asked for by POSITION or from the command line
			// (a null position), and both are RECORDED and let typing continue rather than aborting - the
			// compile goes on to report what the mismatched module could not resolve.
			if (p == null || (p.min < 0 && p.max < 0 && p.file == Position.nullPos.file)) {
				ctx.addDiagnostic("Invalid commandline class : " + Context.sTypePath(m) + " should be " + Context.sTypePath({pack: pkg.pack, name: m.name}), p);
			} else {
				var spack = function(l:Array<String>) return l.length == 0 ? "`package;`" : "`package " + l.join(".") + ";`";
				ctx.addDiagnostic(spack(pkg.pack) + " in " + file + " should be " + spack(m.pack), new Position(p.file, p.min, p.min));
			}
		}
		var requester = ctx.currentModule;
		// A forbidden package met while typing this module adds the position this module was requested at
		// ("referenced here"), unless that is the null position.
		var decls = sameArray(remap, m.pack) ? pkg.decls : remapDecls(pkg.decls, remap, m);
		var loaded = try typeModule(ctx, m, file, decls, p) catch (fp:hxc.core.TypingError.ForbidPackage) {
			addForbidReference(fp, p);
			throw fp;
		};
		addDependency(requester, loaded);
		return loaded;
	}

	// a module loaded through a remap is typedefs to the types of the real package - a private one to
	// Dynamic - after an import of the real module.
	static function remapDecls(decls:Array<hxc.ast.Ast.TypeDecl>, remap:Array<String>, m:Path):Array<hxc.ast.Ast.TypeDecl> {
		var np = Position.nullPos;
		var acc:Array<hxc.ast.Ast.TypeDecl> = [
			{decl: EImport({path: [
				for (s in remap.concat([m.name])) ({
					name:s, pos:np
				} : hxc.ast.Ast.PlacedName)
			], mode: INormal}), pos: np}
		];
		function build<F, D>(priv:Bool, d:hxc.ast.Ast.Definition<F, D>, p:Position):Void {
			var tp:hxc.ast.Ast.TypePath = priv ? {
				tpackage: [],
				tname: "Dynamic",
				tparams: [],
				tsub: null
			} : {
				tpackage: remap,
				tname: d.dName.name,
				tparams: [
					for (tp in d.dParams) TPType({ct: CTPath({
						tpackage: [],
						tname: tp.tpName.name,
						tparams: [],
						tsub: null
					}), pos: np})
				],
				tsub: null
				};
			acc.push({
				decl: ETypedef({
					dName: d.dName,
					dDoc: null,
					dMeta: [],
					dParams: d.dParams,
					dFlags: priv ? [EPrivate] : [],
					dData: {ct: CTPath(tp), pos: np}
				}),
				pos: p
			});
		}
		for (td in decls)
			switch (td.decl) {
				case EClass(d):
					build(Lambda.exists(d.dFlags, f -> f.match(HPrivate)), d, td.pos);
				case EEnum(d):
					build(Lambda.exists(d.dFlags, f -> f.match(EPrivate)), d, td.pos);
				case ETypedef(d):
					build(Lambda.exists(d.dFlags, f -> f.match(EPrivate)), d, td.pos);
				case EAbstract(d):
					build(Lambda.exists(d.dFlags, f -> f.match(AbPrivate)), d, td.pos);
				// Matches an AStatic access at the null position, compared by value.
				case EStatic(d):
					build(Lambda.exists(d.dFlags, a -> a.access.match(AStatic) && a.pos.file == np.file && a.pos.min == np.min && a.pos.max == np.max), d,
						td.pos);
				case EImport(_) | EUsing(_):
			}
		return acc;
	}

	// The FIRST syntax error a DISPLAY FILE parse recorded is reported. A diagnostics run reports it as a
	// parser-error diagnostic instead of aborting, which is how a file with a syntax error still gets a
	// report.
	static function reportDisplayParseError(ctx:Context, file:String):Void {
		if (hxc.parser.Parser.syntaxErrors.length == 0)
			return;
		if (!hxc.parser.Parser.matchesDisplayFile(file))
			return;
		if (ctx.displaySpec == null || ctx.displaySpec.indexOf("@diagnostics") < 0)
			return;
		var e = hxc.parser.Parser.syntaxErrors[0];
		ctx.diagnostics.push({
			message: hxc.parser.ParserError.errorMsg(e.msg),
			pos: e.pos,
			depth: 0,
			severity: hxc.core.Globals.MessageSeverity.Error,
			kind: 4
		});
	}

	public static function loadTypeDef(ctx:Context, path:Path, p:Position, ?sub:String):ModuleType {
		if (hxc.core.PerfCount.on)
			hxc.core.PerfCount.bump("loadTypeDef");
		var tname = sub != null ? sub : path.name;
		// In-module sibling type: a bare unqualified name (no pack, no sub) is resolved
		// `ctx.m.curmod` before the filesystem). This makes a module-level `enum`/class/etc.
		// Declared alongside the main class resolvable without a same-named `.hx` file.
		if (sub == null && path.pack.length == 0 && ctx.currentModule != null) {
			for (mt in ctx.currentModule.types) {
				if (TypeFunctions.tPath(mt).name == tname)
					return mt;
			}
			// The module's own types and then its local IMPORTS are checked, both before any filesystem
			// lookup. Going to disk first would make an imported name that also names a root module load
			// that module too: `import haxe.ds.List` in Lambda would pull in the root List typedef as well.
			var imported = resolveNamedImportType(ctx, ctx.currentModule, tname, p);
			if (imported != null)
				return imported;
		}
		// An unqualified path, with or without a sub-type, walks the current PACKAGE up to the root, the
		// root last. Trying the root first would let a root `Printer.hx` shadow haxe.macro.Printer inside
		// package haxe.macro, and make the root miss one more path for the extern-type loaders.
		// resolveBareType is that walk, with the wildcard imports and the implicit StdTypes import ahead
		// of it.
		if (path.pack.length == 0 && ctx.currentModule != null) {
			if (sub == null) {
				var r = resolveBareType(ctx, ctx.currentModule, tname, p);
				if (r != null)
					return r;
			} else {
				var cpack = ctx.currentModule.path.pack;
				var i = cpack.length;
				while (i >= 1) {
					var r = tryLoadSub(ctx, {pack: cpack.slice(0, i), name: path.name}, sub, p);
					if (r != null)
						return r;
					i--;
				}
			}
		}
		try {
			var m = loadModule(ctx, path, p);
			return findTypeInModule(ctx, m, tname, p);
		} catch (e:ContextError) {
			// Bare unqualified type (empty pack, no sub) with no own `Name.hx`: it may be a sub-type of an
			// implicitly-imported module. The core types in StdTypes (Void/Int/Float/Bool/Null/Dynamic/...)
			// are accessible by bare name via the implicit `import StdTypes`.
			switch (e.kind) {
				case ModuleNotFound(_) | TypeNotFound(_) if (sub == null && path.pack.length == 0 && path.name != "StdTypes"):
					// The walk above found nothing (or there is no current module yet): the one
					// implicit import left is StdTypes itself, read here while it is still being
					// bootstrapped and resolveBareType cannot see it in the LUT.
					var std = loadImportedModule(ctx, {pack: [], name: "StdTypes"}, p);
					try {
						return findTypeInModule(ctx, std, tname, p);
					} catch (_:ContextError) {
						throw e; // Surface the original (more specific) error
					}
				case ModuleNotFound(_) if (sub == null && path.pack.length >= 1 && isModuleName(path.pack[path.pack.length - 1])):
					// A flattened sub-type path (pack ends in the module name, `name` is the sub-type, e.g.
					// `pack.Module.Sub` stored as {pack: [pack, Module], name: Sub}) has no module file of
					// its own; resolve the module from the last pack segment and find the sub-type in it.
					// Only a CAPITALISED segment can be that module: the grammar ends the package at the
					// first one, and a qualified type loads (pack, name) alone, so `nope.Missing` never
					// asks the not-found hook about a module `nope`.
					var mname = path.pack[path.pack.length - 1];
					var mpack = path.pack.slice(0, path.pack.length - 1);
					var m = try loadModuleOpt(ctx, {pack: mpack, name: mname}, p) catch (_:ContextError) null;
					if (m != null) {
						try {
							return findTypeInModule(ctx, m, path.name, p);
						} catch (_:ContextError) {}
					}
					throw e;
				case _:
					throw e;
			}
		}
	}

	static function isModuleName(seg:String):Bool {
		if (seg.length == 0)
			return false;
		var c = seg.charCodeAt(0);
		return c >= "A".code && c <= "Z".code;
	}

	// The first type of that name decides. Reaching a private one from outside its own module and
	// finding none at all are two different errors, with two different wordings.
	public static function findTypeInModule(ctx:Context, m:ModuleDef, tname:String, p:Position):ModuleType {
		for (mt in m.types) {
			if (TypeFunctions.tPath(mt).name != tname)
				continue;
			if (ctx.currentModule != TypeFunctions.tModule(mt) && TypeFunctions.tPrivate(mt))
				throw new ContextError("Cannot access private type " + tname + " in module " + Context.sTypePath(m.path), p,
					TypeNotFound({pack: m.path.pack, name: tname}));
			return mt;
		}
		throw new ContextError("Module " + Context.sTypePath(m.path) + " does not define type " + tname, p, TypeNotFound({pack: m.path.pack, name: tname}));
	}

	/** (non-raising): the public sub-type named `tname` in `m`, or null. */
	public static function findTypeInModuleOpt(m:ModuleDef, tname:String):Null<ModuleType> {
		var types = m.types;
		if (types.length >= 16) {
			var idx = m.hxcNameIndex;
			if (idx == null || m.hxcNameIndexOf != types || m.hxcNameIndexLen != types.length) {
				idx = new haxe.ds.StringMap();
				for (mt in types)
					if (!TypeFunctions.tPrivate(mt)) {
						var n = TypeFunctions.tPath(mt).name;
						if (!idx.exists(n))
							idx.set(n, mt);
					}
				m.hxcNameIndex = idx;
				m.hxcNameIndexOf = types;
				m.hxcNameIndexLen = types.length;
			}
			return idx.get(tname);
		}
		for (mt in types) {
			if (!TypeFunctions.tPrivate(mt) && TypeFunctions.tPath(mt).name == tname)
				return mt;
		}
		return null;
	}

	public static function resolveQualifiedType(ctx:Context, cur:ModuleDef, path:Path, p:Position):Null<ModuleType> {
		if (cur == null)
			return null;

		function fullMatch(mt:ModuleType):Bool {
			var tp = TypeFunctions.tPath(mt);
			return tp.name == path.name && samePack(tp.pack, path.pack);
		}

		for (mt in cur.types) {
			if (!TypeFunctions.tPrivate(mt) && fullMatch(mt))
				return mt;
		}

		var imports = ctx.moduleImports.get(Context.pathKey(cur.path));
		if (imports != null) {
			// Named imports: a `import M;` (sub == null) exposes every sub-type of M by its full path. Load
			// each such module and search its types for a full-path match.
			for (key in imports.names.keys()) {
				var ni = imports.names.get(key);
				if (ni.sub != null) {
					// `import M.Sub;` binds only that sub-type, match its full path directly.
					var r = tryLoadSubFull(ctx, ni.modulePath, path, p);
					if (r != null) {
						imports.markImport(ni.impIdx);
						return r;
					}
					continue;
				}
				var m = {
					var _m = try loadModuleOpt(ctx, ni.modulePath, p) catch (_:ContextError) null;
					if (_m == null)
						continue;
					_m;
				};
				for (mt in m.types)
					if (!TypeFunctions.tPrivate(mt) && fullMatch(mt)) {
						imports.markImport(ni.impIdx);
						return mt;
					}
			}
		}
		return null;
	}

	// Load module `mp`, return its sub-type whose full path == `want` (or null). Used by the
	// qualified-path-via-imports resolver above.
	static function tryLoadSubFull(ctx:Context, mp:Path, want:Path, p:Position):Null<ModuleType> {
		var m = try loadModuleOpt(ctx, mp, p) catch (_:ContextError) return null;
		if (m == null)
			return null;
		for (mt in m.types) {
			var tp = TypeFunctions.tPath(mt);
			if (tp.name == want.name && samePack(tp.pack, want.pack))
				return mt;
		}
		return null;
	}

	// A qualified path is looked for in the module imports too (matching package and type name), newest
	// import first, and the import it is found through is marked used. An alias contributes its temp
	// typedef, at (pack + ["_" + module], alias).
	public static function resolveImportTypeByPath(ctx:Context, cur:ModuleDef, path:Path, p:Position):Null<ModuleType> {
		var imports = ctx.moduleImports.get(Context.pathKey(cur.path));
		if (imports == null)
			return null;
		var k = imports.order.length - 1;
		while (k >= 0) {
			var ni = imports.order[k--];
			var mt:Null<ModuleType> = null;
			if (ni.aliased == true && ni.aliasName != null) {
				if (ni.aliasName != path.name)
					continue;
				if (!samePack(path.pack, ni.modulePath.pack.concat(["_" + ni.modulePath.name])))
					continue;
				if (ni.aliasTypedef == null)
					try
						resolveNamedImportType(ctx, cur, ni.aliasName, p)
					catch (_:Dynamic) {}
				mt = ni.aliasTypedef;
			} else if (ni.sub != null) {
				if (ni.sub != path.name)
					continue;
				mt = tryImportedSub(ctx, ni.modulePath, ni.sub, p);
			} else {
				mt = tryImportedSub(ctx, ni.modulePath, path.name, p);
			}
			if (mt == null)
				continue;
			if (TypeFunctions.tPrivate(mt) && TypeFunctions.tModule(mt) != cur)
				continue;
			var mtPath = TypeFunctions.tPath(mt);
			if (mtPath.name == path.name && samePack(mtPath.pack, path.pack)) {
				imports.markImport(ni.impIdx);
				return mt;
			}
		}
		return null;
	}

	// Named imports: `import M.Sub` / `import M as X` bind their short name; `import M` also exposes every
	// sub-type of M by its own name. An aliased import binds only its alias, never the module's own type
	// names.
	public static function resolveNamedImportType(ctx:Context, cur:ModuleDef, name:String, p:Position):Null<ModuleType> {
		var imports = ctx.moduleImports.get(Context.pathKey(cur.path));
		if (imports == null)
			return null;
		// A PRIVATE type never binds through an import from another module: the import itself is the error,
		// and the name stays unbound.
		inline function visible(r:Null<ModuleType>):Null<ModuleType>
			return r == null ? null : (TypeFunctions.tPrivate(r) && TypeFunctions.tModule(r) != cur ? null : r);
		// A module import with no sub exposes every non-private type of that module by its own name,
		// prepended at that import's position. So which import wins is decided by declaration order alone
		// - it makes no difference whether the name is the module's own or one of its sub-types. Looking
		// the exact name up first instead would let an earlier import beat a later one: `import.hx`
		// bringing in haxe.io.Path would shadow the module's own `import haxe.rtti.CType`, whose Path is
		// the one that binds.
		var named:Null<hxc.context.Context.ImportedName> = null;
		// While a declaration's path is checked, only the declarations before it are in the module imports.
		inline function committed(ni:hxc.context.Context.ImportedName):Bool
			return imports.pathDisplayAt < 0 || ni.impIdx == null || ni.impIdx < imports.pathDisplayAt;
		var k = imports.order.length - 1;
		while (k >= 0) {
			var ni = imports.order[k--];
			if (!committed(ni))
				continue;
			// An ALIAS binds its alias name and nothing else; a SUB-import binds that sub name.
			if (ni.aliased == true && ni.aliasName != null) {
				if (ni.aliasName == name) {
					named = ni;
					break;
				}
				continue;
			}
			if (ni.sub != null) {
				if (ni.sub == name) {
					named = ni;
					break;
				}
				continue;
			}
			// A plain module import exposes the module's TYPES by their own names - it does not bind the
			// module name. Treating the module name as a short name here claimed `FieldAccess` for
			// `import hxc.typing.FieldAccess`, a module whose types are FieldAccessMode/AccessorResolution/
			// FieldAccessTools and which has no type of that name at all, and the break then hid the earlier
			// `import hxc.typing.AccessKind` that really does declare `typedef FieldAccess`. A module that
			// does have a same-named type still resolves, through this same probe.
			var rsub = visible(tryImportedSub(ctx, ni.modulePath, name, p));
			if (rsub != null) {
				imports.markImport(ni.impIdx);
				return rsub;
			}
		}
		if (named == null)
			named = imports.names.get(name);
		if (named != null && committed(named)) {
			// Alias/sub or module-name exact binding. An aliased module import binds the module's
			// main type, not a type named after the alias.
			var sub = named.sub != null ? named.sub : named.modulePath.name;
			var r = visible(tryImportedSub(ctx, named.modulePath, sub, p));
			// `import X in Y` binds Y to a TEMP PRIVATE typedef at (pack + ["_" + module], Y) over the
			// built instance, not to X directly, so signatures resolved through the alias print the typedef.
			// It is never registered in the module.
			if (r != null && named.aliased == true && named.aliasName != null) {
				if (named.aliasTypedef == null) {
					var mi = TypeFunctions.tInfos(r);
					// The instance snapshot needs the heritage linked first. Here that means resolving the
					// target module (idempotent, gated by resolved): an alias used before that module was
					// resolved would otherwise capture the class with superClass still unset, and the alias
					// then fails to unify with its own supertypes.
					try {
						hxc.typing.TypeResolve.resolveModule(ctx, mi.module);
						switch (r) {
							case TClassDecl(rc):
								hxc.typing.TypeResolve.forceQueuedBuild(rc);
							case _:
						}
					} catch (e:Dynamic)
						hxc.core.TypingError.FatalError.pass(e);
					var tPath:Path = {pack: mi.module.path.pack.concat(["_" + mi.module.path.name]), name: named.aliasName};
					// The typedef sits at the ALIAS's own position, which is the declaration every request
					// through the alias reports.
					var tp = named.aliasPos != null ? named.aliasPos : p;
					var td = TypeFunctions.mkTypedef(cur, tPath, tp, tp, TypeFunctions.typeOfModuleType(r));
					td.isPrivate = true;
					td.params = mi.params;
					named.aliasTypedef = TTypeDecl(td);
					// The typedef just built answers when the cursor is on the alias.
					if (hxc.typing.Typer.atDisplayPos(tp))
						hxc.typing.Typer.displayModuleType(ctx, named.aliasTypedef, tp);
				}
				imports.markImport(named.impIdx);
				return named.aliasTypedef;
			}
			if (r != null) {
				imports.markImport(named.impIdx);
				return r;
			}
		}
		return null;
	}

	// Wildcard imports: `import pack.*` resolves `name` as pack.name's type or pack.name module's main
	// type.
	// A sub-type path `Module.Sub` looks in the same packages for the module and then the sub-type in it,
	// moving on to the next package when the module or the type is missing.
	public static function resolveWildcardImportType(ctx:Context, cur:ModuleDef, name:String, p:Position, ?sub:String):Null<ModuleType> {
		var imports = ctx.moduleImports.get(Context.pathKey(cur.path));
		if (imports == null)
			return null;
		for (i in 0...imports.wildcards.length) {
			var wp = imports.wildcards[i];
			// Only the declarations before it, as in resolveNamedImportType.
			if (imports.pathDisplayAt >= 0 && i < imports.wildcardImp.length && imports.wildcardImp[i] >= imports.pathDisplayAt)
				continue;
			var mp:Path = {pack: wp.pack.concat([wp.name]), name: name};
			var r:Null<ModuleType> = null;
			if (sub == null)
				r = tryLoadModuleMain(ctx, mp, p);
			else
				r = tryLoadModuleSub(ctx, mp, sub, p);
			if (r != null) {
				imports.markWildcard(wp);
				return r;
			}
		}
		return null;
	}

	public static function resolveBareType(ctx:Context, cur:ModuleDef, name:String, p:Position):Null<ModuleType> {
		if (cur == null)
			return null;

		for (mt in cur.types) {
			if (TypeFunctions.tPath(mt).name == name)
				return mt;
		}

		{
			var r = resolveNamedImportType(ctx, cur, name, p);
			if (r != null)
				return r;
		}

		// Every module's imports are seeded with the std module's types, so the core types are always
		// available as default imports. Imports are prepended to it, so a core type is found after the
		// named imports and before the wildcard packages are tried and the package prefixes walked. The
		// module is read from the LUT, never loaded from here: an unloaded StdTypes means we are
		// bootstrapping it and there is nothing to seed with.
		{
			var std = ctx.moduleLut.get(Context.pathKey({pack: [], name: "StdTypes"}));
			if (std != null && std != cur) {
				for (mt in std.types)
					if (TypeFunctions.tPath(mt).name == name)
						return mt;
			}
		}

		{
			var r = resolveWildcardImportType(ctx, cur, name, p);
			if (r != null)
				return r;
		}

		var pack = cur.path.pack;
		var i = pack.length;
		while (i >= 0) {
			var tryPack = pack.slice(0, i);
			// Skip re-loading the current module itself (already searched in (A)).
			if (!(tryPack.length == cur.path.pack.length && name == cur.path.name && samePack(tryPack, cur.path.pack))) {
				var r = tryLoadModuleMain(ctx, {pack: tryPack, name: name}, p);
				if (r != null)
					return r;
			}
			i--;
		}
		return null;
	}

	public static function resolveSamePackageSibling(ctx:Context, cur:ModuleDef, name:String, p:Position):Null<ModuleType> {
		if (cur == null)
			return null;
		var pack = cur.path.pack;
		var i = pack.length;
		while (i >= 1) { // I >= 1: never reach the root level (handled by the top-level lookup)
			var tryPack = pack.slice(0, i);
			// Skip the current module itself.
			if (!(tryPack.length == cur.path.pack.length && name == cur.path.name && samePack(tryPack, cur.path.pack))) {
				// EXACT match only: the sibling module must contain a type whose name == `name` the
				// named-import path does, a module like `hxc.core.Type` (whose main enum is `T`, with no `Type`
				// sub-type) would otherwise wrongly bind a bare `Type` to its first public type (`Path`),
				// shadowing the top-level std `Type` class (`Type.enumEq` -> crash). Matches the module name,
				// so a module
				// `pack/Name.hx` is only a hit when it actually declares the type `Name`.
				var tp:Path = {pack: tryPack, name: name};
				var m = try loadModuleOpt(ctx, tp, p) catch (e:ContextError) {
					if (missFor(e, tp))
						null
					else
						throw e;
				};
				if (m != null) {
					var r = findTypeInModuleOpt(m, name);
					if (r != null)
						return r;
				}
			}
			i--;
		}
		return null;
	}

	// tryLoadSub for an import's module, which the importing module's context loaded already
	// (loadImportedModule): reading what the import binds does not flush.
	static function tryImportedSub(ctx:Context, mp:Path, sub:String, p:Position):Null<ModuleType> {
		var m = try loadImportedModule(ctx, mp, p) catch (_:ContextError) return null;
		return findTypeInModuleOpt(m, sub);
	}

	// Load module `mp` and return its sub-type `sub` (or null on any failure). Idempotent /
	// non-throwing, used by the speculative bare-name resolution above.
	static function tryLoadSub(ctx:Context, mp:Path, sub:String, p:Position):Null<ModuleType> {
		var m = try loadModuleOpt(ctx, mp, p) catch (_:ContextError) return null;
		if (m == null)
			return null;
		return findTypeInModuleOpt(m, sub);
	}

	// An unqualified type resolves only through an EXACT type-name match in the module. A module that
	// declares no type of the requested name does not answer here at all; it fails and the unqualified walk
	// carries on outward, which is how a name that also happens to be a module file name still reaches the
	// standard library. There is no first-declared-type fallback: with one, `pack/Type.hx`, declaring only
	// `Foo` and `Bar`, would claim the name `Type` for `Foo` and make the stdlib Type unreachable from
	// anywhere inside `pack`.
	// The walk over the packages catches the module-not-found error for the path it just tried and nothing
	// else: an error the load raised - a build that failed at the load's flush, a file that does not parse
	// - is the answer, not a miss.
	static function missFor(e:ContextError, mp:Path):Bool {
		return switch (e.kind) {
			case ModuleNotFound(q): q.name == mp.name && samePack(q.pack, mp.pack);
			case _: false;
		};
	}

	static function tryLoadModuleSub(ctx:Context, mp:Path, sub:String, p:Position):Null<ModuleType> {
		var m = try loadModuleOpt(ctx, mp, p) catch (e:ContextError) {
			if (missFor(e, mp))
				return null;
			throw e;
		};
		if (m == null)
			return null;
		return findTypeInModuleOpt(m, sub);
	}

	static function tryLoadModuleMain(ctx:Context, mp:Path, p:Position):Null<ModuleType> {
		var m = try loadModuleOpt(ctx, mp, p) catch (e:ContextError) {
			if (missFor(e, mp))
				return null;
			throw e;
		};
		if (m == null)
			return null;
		return findTypeInModuleOpt(m, mp.name);
	}

	static function samePack(a:Array<String>, b:Array<String>):Bool {
		if (a.length != b.length)
			return false;
		for (i in 0...a.length)
			if (a[i] != b[i])
				return false;
		return true;
	}

	/**
	 * Replace `ctx.basic` (currently the stub) with the basic types built from the real loaded
	 * StdTypes/String/Array declarations. Returns the new BasicTypes (also stored on the Context).
	 * Raises if a core type is missing from the loaded modules.
	 */
	public static function initBasicTypes(ctx:Context):BasicTypes {
		var p = Position.nullPos;
		// StdTypes not loading means the standard library itself was not found, and the message says where
		// the compiler looked.
		var stdTypes = try loadModule(ctx, {pack: [], name: "StdTypes"}, p) catch (_:ContextError) {
			var env = Sys.getEnv("HAXE_STD_PATH");
			throw new hxc.core.TypingError(env != null ? "Standard library not found. Please check your `HAXE_STD_PATH` environment variable (current value: \""
				+ env
				+ "\")" : "Standard library not found. You may need to set your `HAXE_STD_PATH` environment variable",
				Position.nullPos);
		};
		function abstractOf(m:ModuleDef, name:String):TAbstract {
			for (mt in m.types)
				switch (mt) {
					case TAbstractDecl(a) if (a.path.name == name):
						return a;
					case _:
				}
			throw new ContextError("core abstract " + name + " not found in " + Context.sTypePath(m.path), p);
		}
		function classOf(m:ModuleDef, name:String):TClass {
			for (mt in m.types)
				switch (mt) {
					case TClassDecl(c) if (c.path.name == name):
						return c;
					case _:
				}
			throw new ContextError("core class " + name + " not found in " + Context.sTypePath(m.path), p);
		}

		// Each basic type is bound as soon as the module declaring it has loaded: StdTypes' abstracts
		// before String loads, String before Array. Binding them only after all three had loaded would
		// leave String's and Array's signatures on the bootstrap stubs, and a stub's module would then
		// enter their dependencies - which a server request re-adds over StdTypes. The record is this
		// context's own (the macro context gets a copy), so it is bound field by field.
		var b = ctx.basic;
		var basic:BasicTypes = {
			tvoid: b.tvoid,
			tint: b.tint,
			tfloat: b.tfloat,
			tbool: b.tbool,
			tnull: b.tnull,
			tstring: b.tstring,
			tarray: b.tarray
		};
		ctx.basic = basic;
		basic.tvoid = TAbstract(abstractOf(stdTypes, "Void"), []);
		basic.tfloat = TAbstract(abstractOf(stdTypes, "Float"), []);
		basic.tint = TAbstract(abstractOf(stdTypes, "Int"), []);
		basic.tbool = TAbstract(abstractOf(stdTypes, "Bool"), []);
		// StdTypes' Dynamic abstract is what a bare Dynamic displays as.
		var aDynamic = abstractOf(stdTypes, "Dynamic");
		if (aDynamic != null)
			TypeFunctions.tDynamicDef.value = TAbstract(aDynamic, TypeFunctions.extractParamTypes(aDynamic.params));
		basic.tnull = TypeFunctions.mkNull.bind(abstractOf(stdTypes, "Null"));
		var stringMod = loadModule(ctx, {pack: [], name: "String"}, p);
		basic.tstring = TInst(classOf(stringMod, "String"), []);
		var arrayMod = loadModule(ctx, {pack: [], name: "Array"}, p);
		var cArray = classOf(arrayMod, "Array");
		basic.tarray = function(t:T) return TInst(cArray, [t]);
		// haxe.EnumTools (the global `using`) loads at typer creation, before any init macro runs, so
		// global metadata registered by one never reaches it: `addGlobalMetadata("", "@:build(...)")`
		// does not build it.
		var enumTools = loadModule(ctx, {pack: ["haxe"], name: "EnumTools"}, p);
		ctx.globalUsing = [
			for (mt in enumTools.types) switch (mt) {
				case TClassDecl(c):
					c;
				case _:
					null;
			}
		].filter(c -> c != null);
		// haxe.Exception is always loaded at typer creation (its closure pulls CallStack/ReadOnlyArray,
		// whose `to Iterable` unify marks Array.iterator)
		loadModule(ctx, {pack: ["haxe"], name: "Exception"}, p);
		return basic;
	}

	// The abstract's synthetic `<Name>_Impl_` EClass is built from the abstract's own declaration, and
	// everything downstream that wants the SYNTAX of an impl field looks it up under the impl's path.
	// Rebuilding it is what lets a module served back from the cache be re-inspected field by field (the
	// display check of a KAbstractImpl class).
	public static function registerAbstractImplDecl(ctx:Context, c:TClass, a:TAbstract, d:Definition<AbstractFlag, Array<ClassField>>):Void {
		var implDef:Definition<ClassFlag, Array<ClassField>> = {
			dName: {name: c.path.name, pos: c.pos},
			dDoc: null,
			dParams: [],
			dMeta: c.meta,
			dFlags: [HPrivate],
			dData: abstractImplFields(ctx, c, a, d)
		};
		ctx.declSet(Context.pathKey(c.path), {decl: EClass(implDef), pos: c.pos});
	}

	// The abstract's own fields as the IMPL class declares them (the `this` argument injected, `new`
	// renamed).
	public static function abstractImplFields(ctx:Context, c:TClass, a:TAbstract, d:Definition<AbstractFlag, Array<ClassField>>):Array<ClassField> {
		var p = c.pos;
		var aTParams:Array<TypeParamOrConst> = [
			for (tp in d.dParams)
				TPType({ct: CTPath({
					tpackage: [],
					tname: tp.tpName.name,
					tparams: [],
					tsub: null
				}), pos: p})
		];
		var aT:TypeHint = hxc.typing.Typeload.synthesizedHint({ct: CTPath({
			tpackage: [],
			tname: d.dName.name,
			tparams: aTParams,
			tsub: null
		}), pos: p});
		var thisT:TypeHint = aT;
		for (fl in d.dFlags)
			switch (fl) {
				case AbOver(t):
					thisT = t;
					break;
				case _:
			}
		return [for (f in d.dData) transformAbstractField(thisT, aT, a, f, ctx)];
	}

	public static function transformAbstractField(thisT:TypeHint, aT:TypeHint, a:TAbstract, f:ClassField, ?com:Context):ClassField {
		var stat = false;
		for (acc in f.cffAccess)
			if (acc.access == AStatic)
				stat = true;
		var p = f.cffPos;
		switch (f.cffKind) {
			// A non-static abstract property may only read through get or never and write through set or
			// never. An abstract has no storage to back anything else, and an @:enum field is exempt
			// because it is a constant, not a property.
			case FProp(get, set, _, _)
				if (!stat
					&& !((get.name == "get" || get.name == "never") && (set.name == "set" || set.name == "never"))
					&& !TypeFunctions.hasMeta(":enum", f.cffMeta)):
				throw new ContextError("Member property accessors must be get/set or never", p);
			// @:isVar asks for exactly the storage an abstract does not have. Reporting it here keeps its
			// order relative to the accessor check above, which runs first either way.
			case FProp(_, _, _, _) if (!stat && TypeFunctions.hasMeta(":isVar", f.cffMeta)):
				throw new ContextError("Abstract properties cannot be real variables", p);
			case FVar(_, _) if (!stat && !a.isEnum):
				// A plain member var has no storage on an abstract; enum abstract constants stay legal.
				throw new ContextError("Cannot declare member variable in abstract", p);
			case FFun(fu) if (f.cffName.name == "new" && !stat):
				// A @:multiType constructor is a declaration only (the concrete map is picked by the
				// multi-type cast), so it is marked extern and later dropped with the extern fields - no
				// storage or reflection is generated for it.
				var access = f.cffAccess;
				if (TypeFunctions.hasMeta(":multiType", a.meta)) {
					for (acc in access)
						if (acc.access == AInline)
							throw new ContextError("inline on MultiType constructor", f.cffPos);
					if (fu.fExpr != null && com != null)
						com.addDiagnostic("MultiType constructors cannot have a body", f.cffPos);
					access = [({access: AExtern, pos: Position.nullPos} : PlacedAccess)].concat(access);
				}
				for (acc in f.cffAccess)
					if (acc.access == AMacro)
						throw new ContextError("Invalid modifier: macro on abstract constructor", acc.pos);
				// The synthetic `this` var has no position of its own. Giving it the field's would make it
				// enclose the whole constructor body, and a display question anywhere inside would be answered
				// by it instead.
				var thisVar:EVar = {
					evName: {name: "this", pos: Position.nullPos},
					evFinal: false,
					evStatic: false,
					evType: thisT,
					evExpr: null,
					evMeta: [{name: ":this", params: [], pos: Position.nullPos}]
				};
				// The generated expression positions must not shadow the real code: every node this rewrite
				// injects, and the block it wraps them in, is built at a ZERO-WIDTH position. With the
				// field's own span they would enclose the whole constructor, and a display question
				// anywhere inside would be answered by them.
				var pgen = new Position(p.file, p.min, p.min);
				var initE = new Expr(EVars([thisVar]), pgen);
				var retE = new Expr(EReturn(new Expr(ECast(new Expr(EConst(CIdent("this")), pgen), null), pgen)), pgen);
				// The body becomes one block: the init, the original statements (or the single expression),
				// then the
				// return.
				var newExpr:Null<Expr> = switch (fu.fExpr) {
					case null: null;
					case e: switch (e.expr) {
							case EBlock(el): new Expr(EBlock([initE].concat(el).concat([retE])), pgen);
							case _: new Expr(EBlock([initE, e, retE]), pgen);
						}
				};
				var fu2:Func = {
					fParams: fu.fParams,
					fArgs: fu.fArgs,
					fType: aT,
					fExpr: newExpr
				};
				// The injected entry gets the null position, not the field's own.
				var meta = f.cffMeta.after([
					({name: ":noCompletion", params: [], pos: Position.nullPos} : hxc.ast.Ast.MetadataEntry)
				]);
				// Renamed to `_new` and otherwise as declared: not being static is what makes it an
				// abstract member.
				var cff:ClassField = {
					cffName: {name: "_new", pos: f.cffName.pos},
					cffDoc: f.cffDoc,
					cffPos: f.cffPos,
					cffMeta: meta,
					cffAccess: access,
					cffKind: FFun(fu2)
				};
				return cff;
			case FFun(fu) if (!stat):
				// A cast function is called with no receiver, so it has to be static; the member form would
				// never be reachable.
				if (TypeFunctions.hasMeta(":from", f.cffMeta))
					throw new ContextError("@:from cast functions must be static", f.cffPos);
				// Only the kind is replaced by the function: a member stays as declared. Its `this` argument is
				// added to the typed arguments only.
				return {
					cffName: f.cffName,
					cffDoc: f.cffDoc,
					cffPos: f.cffPos,
					cffMeta: f.cffMeta,
					cffAccess: f.cffAccess,
					cffKind: FFun(fu)
				};
			case _:
				return f;
		}
	}

	public static function buildEnumAbstract(basic:BasicTypes, a:TAbstract, aT:TypeHint, fields:Array<ClassField>, ?com:Context):Void {
		// The implementation class (extern for an extern abstract) decides whether value-less members
		// keep a synthesized value.
		var c = a.impl;
		var modeInt = hxc.core.TypeUnification.doesUnify(a.thisType, basic.tint);
		var modeString = !modeInt && hxc.core.TypeUnification.doesUnify(a.thisType, basic.tstring);
		var intCounter = 0;

		inline function fieldIsSet(field:ClassField):Bool {
			return switch (field.cffKind) {
				case FVar(t, e) if (t != null && e != null && (switch (e.expr) {
					case ECast(_, _): true;
					case _: false;
				})):
					var hasInline = false;
					for (acc in field.cffAccess)
						if (acc.access == AInline)
							hasInline = true;
					hasInline;
				case _: false;
			};
		}
		inline function setField(field:ClassField, ct:Null<TypeHint>, e:Expr):Void {
			field.cffAccess = [({access: AInline, pos: Position.nullPos} : PlacedAccess)].concat(field.cffAccess);
			var castE = new Expr(ECast(e, null), e.pos);
			field.cffKind = FVar(ct, castE);
		}

		for (field in fields) {
			switch (field.cffKind) {
				case FVar(ct, eo):
					var isStatic = false;
					for (acc in field.cffAccess)
						if (acc.access == AStatic)
							isStatic = true;
					if (isStatic || fieldIsSet(field))
						continue;

					// APrivate / APublic (recorded; conflict -> error). Result drives cffAccess.
					// VUnknown -> default APublic.
					var visibility:Null<PlacedAccess> = null; // Null => VUnknown
					for (acc in field.cffAccess)
						switch (acc.access) {
							case AExtern:
								// The error is recorded and the access loop continues, so a second extern member reports
								// too; raising would end the module at the first one. Same shape as the Value required arm
								// below.
								if (com != null) com.addDiagnostic("Invalid modifier: extern on field of enum abstract", acc.pos);
							case APrivate | APublic:
								// A second visibility reports against the previous one, then becomes the
								// tracked visibility itself.
								if (visibility != null && com != null) {
									var name = switch (visibility.access) {
										case APublic: "public";
										case _: "private";
									};
									com.addDiagnostic("Conflicting access modifier " + name, acc.pos);
									com.addDiagnostic("Conflicts with this", visibility.pos, 1);
								}
								visibility = acc;
							case _:
						}
					field.cffAccess = [visibility != null ? visibility : {access: APublic, pos: Position.nullPos}];
					// An abstract member var gets `:impl` prepended, which is what an enum abstract value is (it
					// is not declared static). It goes on after `:enum` and before the `:value` the
					// var binding adds, so the three print in the order value, impl, enum.
					// This is the one site that adds it, in variable creation. A value-less member of an EXTERN
					// enum abstract becomes a property instead, which goes through property creation and never
					// gets it - `:enum` alone prints there.
					var staysVar = !(eo == null && TypeFunctions.hasClassFlag(c, CExtern));
					var added:Metadata = staysVar ? [
						{name: ":impl", params: [], pos: Position.nullPos},
						{name: ":enum", params: [], pos: Position.nullPos}
					] : [{name: ":enum", params: [], pos: Position.nullPos}];
					field.cffMeta = added.concat(field.cffMeta);
					var effCt:TypeHint = ct != null ? ct : aT;

					switch (eo) {
						case null:
							// On an extern implementation a value-less member keeps no synthesized value:
							// it stays a real extern property so it compiles to a native field access (its
							// value comes from the platform), rather than getting an inline ordinal/string.
							if (TypeFunctions.hasClassFlag(c, CExtern)) {
								field.cffKind = FProp({name: "default", pos: Position.nullPos}, {name: "never", pos: Position.nullPos}, effCt, null);
							} else if (modeString) {
								// The enum abstract build synthesizes both the String and the Int value at
								// the null position, and the cast that wraps them sits at that position
								// too. The field position would give the generated boot assignments a real
								// file and line, so a target that emits position info per statement would
								// print the declaration line instead of "?" and line 1.
								setField(field, effCt, new Expr(EConst(CString(field.cffName.name, SDoubleQuotes)), Position.nullPos));
							} else if (modeInt) {
								setField(field, effCt, new Expr(EConst(CInt(Std.string(intCounter), null)), Position.nullPos));
								intCounter++;
							} else {
								// "Value required" is recorded and the build carries on to the next member. Raising would
								// reach resolveModule's ContextError arm, mark the whole module errored and abandon every
								// declaration after it; on an abstract whose underlying type is not resolved yet, that one
								// raise would cascade into every sibling enum abstract reading as "Cannot access private
								// field", because their impls were never built. The member simply gets no synthesised
								// value.
								if (com != null)
									com.addDiagnostic("Value required", field.cffPos);
							}
						case e:
							// Re-syncs the counter to that+1.
							if (modeInt)
								switch (e.expr) {
									case EConst(CInt(s, null)):
										var iv = Std.parseInt(s);
										if (iv != null) intCounter = iv + 1;
									case _:
								}
							setField(field, effCt, e);
					}
				case _:
			}
		}
	}

	static function hasClassFlag(flags:Array<ClassFlag>, f:ClassFlag):Bool {
		for (x in flags)
			if (Type.enumEq(x, f))
				return true;
		return false;
	}

	static function hasEnumFlag(flags:Array<EnumFlag>, f:EnumFlag):Bool {
		for (x in flags)
			if (Type.enumEq(x, f))
				return true;
		return false;
	}

	static function hasAbstractFlag(flags:Array<AbstractFlag>, f:AbstractFlag):Bool {
		// AbFrom/AbTo/AbOver carry args; we only test the niladic AbPrivate/AbEnum/AbExtern.
		for (x in flags)
			if (Type.enumEq(x, f))
				return true;
		return false;
	}

	static function sameArray(a:Array<String>, b:Array<String>):Bool {
		if (a.length != b.length)
			return false;
		for (i in 0...a.length)
			if (a[i] != b[i])
				return false;
		return true;
	}
}
