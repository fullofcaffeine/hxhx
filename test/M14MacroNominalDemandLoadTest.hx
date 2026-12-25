import haxe.ds.StringMap;
import haxe.io.Path;
import haxe.macro.Type;
import hxhx.macro.MacroCallTyper;
import hxhx.macro.MacroContextHostServices;
import hxhx.macro.MacroState;
import hxhx.macro.MacroTypeComplexType;
import hxhx.macro.MacroTypeServices;
import hxhx.macro.MacroTypeText;
import hxhx.macro.MacroTypeUnsupported;
import hxhxmacrohost.MacroTypeWire;
import sys.FileSystem;
import sys.io.File;

/**
	TDD regression suite for `haxe_ocaml-vjn38` (Slice F2-6):
	- Demand-loading unloaded nominal declarations in `MacroTypeServices` (`writeType`,
	  `classApplication`, `toComplexType`, `typeString`) for top-level stdlib types (`Array<Int>`),
	  packaged types (`haxe.ds.StringMap<Int>`), and module sub-types (`haxe.macro.Expr.ExprDef`).
	- SCC-ordered signature waves in `ModuleLoader` so downstream build macros inspecting a parent
	  class's `Array<T>` fields (`Child extends Parent` -> `Array <-> ArrayIterator`) see `Array`
	  published and ready.
	- On-demand publication of queued `Preparing` sibling modules in genuine mutual signature cycles
	  (`CycleA <-> CycleB`) during `beforePublish`.
	- Preservation of `MacroTypeUnsupported` for truly nonexistent nominal types.
**/
class M14MacroNominalDemandLoadTest {
	static function main():Void {
		final root = Path.normalize(".tmp/m14_macro_nominal_demand_load_" + Std.string(Date.now().getTime()));
		deleteTree(root);
		FileSystem.createDirectory(root);
		var failure:Null<String> = null;
		try {
			verifyUnloadedTopLevelStdlibArray(root);
			verifyUnloadedPackagedAndSubType(root);
			verifyUnloadedSuperClassApplication(root);
			verifyBuildMacroParentArrayFieldWave(root);
			verifyMutualCyclePreparingNominal(root);
			verifyNonexistentNominalThrowsUnsupported(root);
			MacroState.reset();
		} catch (error:String) {
			failure = error;
		} catch (error:haxe.Exception) {
			failure = error.message;
		}
		deleteTree(root);
		if (failure != null)
			throw failure;
		Sys.println("M14_MACRO_NOMINAL_DEMAND_LOAD:PASS");
	}

	static function verifyUnloadedTopLevelStdlibArray(root:String):Void {
		MacroState.reset();
		final srcDir = Path.join([root, "unloaded_array", "src"]);
		ensureDirectory(srcDir);
		final mainFile = Path.join([srcDir, "Main.hx"]);
		File.saveContent(mainFile, "class Main {\n\tstatic function main():Void {}\n}\n");

		final setup = coldTyper(mainFile, "Main", "", [srcDir]);
		require(setup.index.getByFullName("Array") == null, "precondition: Array must not be loaded in TyperIndex yet");

		final arrayInt = TyType.nominal(new TyNominalTypeId("Array"), [TyType.fromHintText("Int")]);
		final typer:MacroCallTyper = {
			context: setup.context,
			loader: setup.loader,
			localType: arrayInt
		};
		final services = MacroContextHostServices.forCall(mainFile, null, typer);
		final wire = new MacroTypeWire(request -> MacroContextHostServices.handle(services, request));

		final local = wire.getLocalType();
		require(local != null, "getLocalType() for unloaded Array<Int> must not be null");
		switch local {
			case TInst(ref, params):
				final cls = ref.get();
				require(cls.name == "Array" && cls.module == "Array", "expected Array class, got " + cls.module + "." + cls.name);
				require(params.length == 1, "expected 1 type argument on Array<Int>");
				final fieldNames = [for (f in cls.fields.get()) f.name];
				require(fieldNames.indexOf("push") >= 0 && fieldNames.indexOf("length") >= 0, "Array fields missing: " + fieldNames.join(","));
			case other:
				throw "expected TInst(Array, [Int]), got " + Std.string(other);
		}
		require(wire.toString(local) == "Array<Int>", "TypeTools.toString(Array<Int>) got: " + wire.toString(local));
		final ct = wire.toComplexType(local);
		require(ct != null, "toComplexType(Array<Int>) must not be null");
		final printed = new haxe.macro.Printer().printComplexType(ct);
		require(printed == "Array<StdTypes.Int>", "toComplexType(Array<Int>) printed: " + printed);
		require(MacroState.getContextUnsupported() == 0, "demand-loaded Array<Int> must record zero unsupported responses");

		// Verify MacroTypeText.print and MacroTypeComplexType.build demand-load directly on cold indexes
		// (without writeType having loaded Array first).
		final coldText = coldTyper(mainFile, "Main", "", [srcDir]);
		require(coldText.index.getByFullName("Array") == null, "precondition: coldText Array must be unloaded");
		final textServices = new MacroTypeServices(coldText.context, coldText.loader, mainFile);
		final textOut = MacroTypeText.print(arrayInt, coldText.index, textServices.resolveNominalInfo);
		require(textOut == "Array<Int>", "direct MacroTypeText.print demand-load got: " + textOut);
		require(coldText.index.getByFullName("Array") != null, "MacroTypeText.print must have populated Array");

		final coldComplex = coldTyper(mainFile, "Main", "", [srcDir]);
		require(coldComplex.index.getByFullName("Array") == null, "precondition: coldComplex Array must be unloaded");
		final complexServices = new MacroTypeServices(coldComplex.context, coldComplex.loader, mainFile);
		final complexOut = MacroTypeComplexType.build(arrayInt, coldComplex.index, mainFile, complexServices.resolveNominalInfo);
		require(complexOut != null, "direct MacroTypeComplexType.build demand-load must not be null");
		final complexPrinted = new haxe.macro.Printer().printComplexType(complexOut);
		require(complexPrinted == "Array<StdTypes.Int>", "direct MacroTypeComplexType.build got: " + complexPrinted);
		require(coldComplex.index.getByFullName("Array") != null, "MacroTypeComplexType.build must have populated Array");
	}

	static function verifyUnloadedPackagedAndSubType(root:String):Void {
		MacroState.reset();
		final srcDir = Path.join([root, "unloaded_packaged", "src"]);
		ensureDirectory(srcDir);
		final mainFile = Path.join([srcDir, "Main.hx"]);
		File.saveContent(mainFile, "class Main {\n\tstatic function main():Void {}\n}\n");

		final setup = coldTyper(mainFile, "Main", "", [srcDir]);
		require(setup.index.getByFullName("haxe.ds.StringMap") == null, "precondition: haxe.ds.StringMap must be unloaded");
		require(setup.index.getByFullName("haxe.macro.Expr.ExprDef") == null, "precondition: haxe.macro.Expr.ExprDef must be unloaded");

		// 1. Packaged class: haxe.ds.StringMap<Int>
		final mapType = TyType.nominal(new TyNominalTypeId("haxe.ds.StringMap"), [TyType.fromHintText("Int")]);
		final mapServices = MacroContextHostServices.forCall(mainFile, null, {
			context: setup.context,
			loader: setup.loader,
			localType: mapType
		});
		final mapWire = new MacroTypeWire(request -> MacroContextHostServices.handle(mapServices, request));
		final mapLocal = mapWire.getLocalType();
		require(mapLocal != null, "getLocalType() for unloaded haxe.ds.StringMap<Int> must succeed");
		require(mapWire.toString(mapLocal) == "haxe.ds.StringMap<Int>", "StringMap toString: " + mapWire.toString(mapLocal));
		final mapCt = mapWire.toComplexType(mapLocal);
		require(mapCt != null
			&& new haxe.macro.Printer().printComplexType(mapCt) == "haxe.ds.StringMap<StdTypes.Int>", "StringMap toComplexType mismatch");

		// 2. Module sub-type: haxe.macro.Expr.ExprDef
		final exprDefType = TyType.nominal(new TyNominalTypeId("haxe.macro.Expr.ExprDef"), []);
		final subServices = MacroContextHostServices.forCall(mainFile, null, {
			context: setup.context,
			loader: setup.loader,
			localType: exprDefType
		});
		final subWire = new MacroTypeWire(request -> MacroContextHostServices.handle(subServices, request));
		final subLocal = subWire.getLocalType();
		require(subLocal != null, "getLocalType() for unloaded haxe.macro.Expr.ExprDef must succeed");
		switch subLocal {
			case TEnum(ref, params):
				final en = ref.get();
				require(en.name == "ExprDef" && en.module == "haxe.macro.Expr", "expected haxe.macro.Expr.ExprDef, got "
					+ en.module
					+ "."
					+ en.name);
				require(params.length == 0, "ExprDef has no type parameters");
			case other:
				throw "expected TEnum(ExprDef), got " + Std.string(other);
		}
		require(subWire.toString(subLocal) == "haxe.macro.ExprDef", "ExprDef toString: " + subWire.toString(subLocal));
		final subCt = subWire.toComplexType(subLocal);
		require(subCt != null
			&& new haxe.macro.Printer().printComplexType(subCt) == "haxe.macro.Expr.ExprDef", "ExprDef toComplexType mismatch");
		require(MacroState.getContextUnsupported() == 0, "packaged and sub-type demand load must record zero unsupported responses");
	}

	static function verifyUnloadedSuperClassApplication(root:String):Void {
		MacroState.reset();
		final srcDir = Path.join([root, "unloaded_super", "src"]);
		ensureDirectory(srcDir);
		final baseFile = Path.join([srcDir, "SuperHolder.hx"]);
		final subFile = Path.join([srcDir, "SubHolder.hx"]);
		File.saveContent(baseFile, "class SuperHolder {\n\tpublic function ping():Int return 1;\n}\n");
		File.saveContent(subFile, "class SubHolder extends SuperHolder {\n\tpublic function run():Void {}\n}\n");

		// Build TyperIndex with SubHolder registered + published while SuperHolder is only on classpath.
		final subParsed = ParserStage.parse(File.getContent(subFile), subFile);
		final subResolved = new ResolvedModule("SubHolder", subFile, subParsed);
		final baseParsed = ParserStage.parse(File.getContent(baseFile), baseFile);
		final baseResolved = new ResolvedModule("SuperHolder", baseFile, baseParsed);
		final index = TyperIndex.buildHeaders([subResolved, baseResolved]);
		index.publishResolvedModule(subResolved);
		// SuperHolder has a header identity so SubHolder.superType is nominal(SuperHolder),
		// but SuperHolder itself is NOT published in index.byFullName yet.
		require(index.getByFullName("SuperHolder") == null, "precondition: SuperHolder must not be published yet");
		final std = FileSystem.absolutePath(M14Stage0StdPath.locate());
		final loader = new ModuleLoader([srcDir, std], new StringMap<String>(), index, _ -> false);
		final subInfo = index.getByFullName("SubHolder");
		require(subInfo != null, "precondition: SubHolder must be published");
		final decl = subParsed.getDecl();
		final context = new TyperContext(index, subFile, "SubHolder", "", HxModuleDecl.getDirectives(decl), "SubHolder", loader, []);
		final services = MacroContextHostServices.forCall(subFile, null, {
			context: context,
			loader: loader,
			localType: MacroTypeServices.nominalTypeOf(subInfo)
		});
		final wire = new MacroTypeWire(request -> MacroContextHostServices.handle(services, request));

		switch wire.getLocalType() {
			case TInst(ref, _):
				final cls = ref.get();
				require(cls.superClass != null, "SubHolder.superClass must be present");
				final sup = cls.superClass.t.get();
				require(sup.name == "SuperHolder", "expected SuperHolder, got " + sup.name);
				final fieldNames = [for (f in sup.fields.get()) f.name];
				require(fieldNames.indexOf("ping") >= 0, "SuperHolder.fields must include ping: " + fieldNames.join(","));
			case other:
				throw "expected TInst(SubHolder), got " + Std.string(other);
		}
		require(MacroState.getContextUnsupported() == 0, "superClass demand load must record zero unsupported responses");
	}

	static function verifyBuildMacroParentArrayFieldWave(root:String):Void {
		MacroState.reset();
		final srcDir = Path.join([root, "wave_parent_array", "src"]);
		ensureDirectory(srcDir);
		final parentFile = Path.join([srcDir, "ParentSuite.hx"]);
		final childFile = Path.join([srcDir, "ChildSuite.hx"]);
		File.saveContent(parentFile, [
			"class ParentSuite {",
			"\tpublic function checkArrays<T>(expected:Array<T>, actual:Array<T>):Void {}",
			"}"
		].join("\n"));
		File.saveContent(childFile, [
			"class ChildSuite extends ParentSuite {",
			"\tpublic function testArrow():Void {}",
			"}"
		].join("\n"));

		final std = FileSystem.absolutePath(M14Stage0StdPath.locate());
		final childParsed = ParserStage.parse(File.getContent(childFile), childFile);
		final childResolved = new ResolvedModule("ChildSuite", childFile, childParsed);
		final index = TyperIndex.buildHeaders([childResolved]);

		var inspectedChild = false;
		var arrayWasReadyBeforeChildBuild = false;
		var sawCheckArrays = false;
		final loader = new ModuleLoader([srcDir, std], new StringMap<String>(), index, _ -> false, false, null, null, null, (mod, idx, ldr) -> {
			final mp = ResolvedModule.getModulePath(mod);
			if (mp == "ChildSuite") {
				inspectedChild = true;
				arrayWasReadyBeforeChildBuild = idx.getByFullName("Array") != null;
				final classes = HxModuleDecl.getClasses(ResolvedModule.getParsed(mod).getDecl());
				idx.publishPreBuildClassHeader(mod, classes[0]);
				final childInfo = idx.getByFullName("ChildSuite");
				require(childInfo != null, "ChildSuite pre-build header must exist");
				final modDecl = ResolvedModule.getParsed(mod).getDecl();
				final ctx = new TyperContext(idx, childFile, "ChildSuite", "", HxModuleDecl.getDirectives(modDecl), "ChildSuite", ldr, []);
				final services = MacroContextHostServices.forCall(childFile, null, {
					context: ctx,
					loader: ldr,
					localType: MacroTypeServices.nominalTypeOf(childInfo)
				});
				final wire = new MacroTypeWire(request -> MacroContextHostServices.handle(services, request));
				switch wire.getLocalType() {
					case TInst(ref, _):
						final cls = ref.get();
						require(cls.superClass != null, "ChildSuite.superClass must exist during beforePublish");
						final superCls = cls.superClass.t.get();
						for (field in superCls.fields.get()) {
							if (field.name == "checkArrays") {
								sawCheckArrays = true;
								final sigText = wire.toString(field.type);
								require(sigText.indexOf("Array<checkArrays.T>") >= 0,
									"expected Array<checkArrays.T> in ParentSuite.checkArrays signature, got: " + sigText);
								final sigCt = wire.toComplexType(field.type);
								require(sigCt != null, "toComplexType on ParentSuite.checkArrays must succeed");
							}
						}
					case other:
						throw "expected TInst(ChildSuite), got " + Std.string(other);
				}
			}
			return mod;
		});
		loader.markResolvedAlready([childResolved]);
		require(inspectedChild, "beforePublish must have inspected ChildSuite");
		require(arrayWasReadyBeforeChildBuild, "SCC-ordered signature wave must publish Array before ChildSuite build macro runs");
		require(sawCheckArrays, "build macro inspection of ParentSuite.fields must include checkArrays");
		require(MacroState.getContextUnsupported() == 0, "parent Array<T> inspection during build macro must record zero unsupported responses");
	}

	static function verifyMutualCyclePreparingNominal(root:String):Void {
		MacroState.reset();
		final srcDir = Path.join([root, "mutual_cycle", "src"]);
		ensureDirectory(srcDir);
		final aFile = Path.join([srcDir, "CycleA.hx"]);
		final bFile = Path.join([srcDir, "CycleB.hx"]);
		File.saveContent(aFile, "class CycleA {\n\tpublic var other:CycleB;\n}\n");
		File.saveContent(bFile, "class CycleB {\n\tpublic var back:CycleA;\n\tpublic function mark():Int return 42;\n}\n");

		final std = FileSystem.absolutePath(M14Stage0StdPath.locate());
		final aParsed = ParserStage.parse(File.getContent(aFile), aFile);
		final aResolved = new ResolvedModule("CycleA", aFile, aParsed);
		final index = TyperIndex.buildHeaders([aResolved]);

		var inspectedCycle = false;
		final loader = new ModuleLoader([srcDir, std], new StringMap<String>(), index, _ -> false, false, null, null, null, (mod, idx, ldr) -> {
			final mp = ResolvedModule.getModulePath(mod);
			if (!inspectedCycle && (mp == "CycleA" || mp == "CycleB")) {
				inspectedCycle = true;
				final peerName = mp == "CycleA" ? "CycleB" : "CycleA";
				require(idx.getByFullName(peerName) == null, "precondition: mutual-cycle peer " + peerName + " is still Preparing");
				final classes = HxModuleDecl.getClasses(ResolvedModule.getParsed(mod).getDecl());
				idx.publishPreBuildClassHeader(mod, classes[0]);
				final modDecl = ResolvedModule.getParsed(mod).getDecl();
				final ctx = new TyperContext(idx, ResolvedModule.getFilePath(mod), mp, "", HxModuleDecl.getDirectives(modDecl), mp, ldr, []);
				final peerType = TyType.nominal(new TyNominalTypeId(peerName), []);
				final services = MacroContextHostServices.forCall(ResolvedModule.getFilePath(mod), null, {
					context: ctx,
					loader: ldr,
					localType: peerType
				});
				final wire = new MacroTypeWire(request -> MacroContextHostServices.handle(services, request));
				final local = wire.getLocalType();
				require(local != null, "demand-loading Preparing peer " + peerName + " must succeed");
				require(wire.toString(local) == peerName, "peer toString: " + wire.toString(local));
			}
			return mod;
		});
		loader.markResolvedAlready([aResolved]);
		require(inspectedCycle, "beforePublish must have inspected the mutual cycle");
		require(index.getByFullName("CycleA") != null
			&& index.getByFullName("CycleB") != null, "both CycleA and CycleB must be published");
		require(MacroState.getContextUnsupported() == 0, "mutual-cycle demand load must record zero unsupported responses");
	}

	static function verifyNonexistentNominalThrowsUnsupported(root:String):Void {
		MacroState.reset();
		final srcDir = Path.join([root, "missing_nominal", "src"]);
		ensureDirectory(srcDir);
		final mainFile = Path.join([srcDir, "Main.hx"]);
		File.saveContent(mainFile, "class Main {\n\tstatic function main():Void {}\n}\n");

		final setup = coldTyper(mainFile, "Main", "", [srcDir]);
		final ghost = TyType.nominal(new TyNominalTypeId("no.such.pkg.GhostNominal"), []);
		final services = MacroContextHostServices.forCall(mainFile, null, {
			context: setup.context,
			loader: setup.loader,
			localType: ghost
		});
		final wire = new MacroTypeWire(request -> MacroContextHostServices.handle(services, request));

		final beforeUnsupported = MacroState.getContextUnsupported();
		final err = try {
			wire.getLocalType();
			"";
		} catch (error:String) {
			error;
		};
		require(err.indexOf("macro context: unsupported:") >= 0 && err.indexOf("has no declaration in this compilation") >= 0,
			"expected MacroTypeUnsupported wire error for nonexistent nominal, got: " + err);
		require(MacroState.getContextUnsupported() == beforeUnsupported + 1, "nonexistent nominal must increment unsupported counter");

		final textThrew = try {
			MacroTypeText.print(ghost, setup.index);
			false;
		} catch (_:MacroTypeUnsupported) {
			true;
		};
		require(textThrew, "MacroTypeText.print must throw MacroTypeUnsupported for nonexistent nominal");

		final complexThrew = try {
			MacroTypeComplexType.build(ghost, setup.index, mainFile);
			false;
		} catch (_:MacroTypeUnsupported) {
			true;
		};
		require(complexThrew, "MacroTypeComplexType.build must throw MacroTypeUnsupported for nonexistent nominal");
	}

	static function coldTyper(file:String, modulePath:String, packagePath:String, extraClassPaths:Array<String>):{
		index:TyperIndex,
		loader:ModuleLoader,
		context:TyperContext
	} {
		final parsed = ParserStage.parse(File.getContent(file), file);
		final resolved = new ResolvedModule(modulePath, file, parsed);
		final index = TyperIndex.buildHeaders([resolved]);
		final std = FileSystem.absolutePath(M14Stage0StdPath.locate());
		final classPaths = extraClassPaths.concat([std]);
		final loader = new ModuleLoader(classPaths, new StringMap<String>(), index, _ -> false);
		loader.markResolvedAlready([resolved]);
		final decl = parsed.getDecl();
		final directives = HxModuleDecl.getDirectives(decl);
		final resolvedDirectives = TyperStage.resolveModuleDirectives(directives, packagePath, modulePath, index, loader);
		return {
			index: index,
			loader: loader,
			context: new TyperContext(index, file, modulePath, packagePath, directives, modulePath, loader, resolvedDirectives)
		};
	}

	static function ensureDirectory(path:String):Void {
		final normalized = Path.normalize(path);
		if (FileSystem.exists(normalized))
			return;
		final parent = Path.directory(normalized);
		if (parent != null && parent.length > 0 && parent != normalized)
			ensureDirectory(parent);
		if (!FileSystem.exists(normalized))
			FileSystem.createDirectory(normalized);
	}

	static function deleteTree(path:String):Void {
		if (!FileSystem.exists(path))
			return;
		if (FileSystem.isDirectory(path)) {
			for (entry in FileSystem.readDirectory(path))
				deleteTree(Path.join([path, entry]));
			FileSystem.deleteDirectory(path);
		} else {
			FileSystem.deleteFile(path);
		}
	}

	static function require(condition:Bool, message:String):Void {
		if (!condition)
			throw message;
	}
}
