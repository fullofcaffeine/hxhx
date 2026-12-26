package hxhx.macro;

import haxe.io.Bytes;
import hxhx.macro.MacroState.MacroGenerateHook;
import hxhx.macro.MacroState.MacroCustomMetadataSnapshot;
import hxhx.macro.MacroState.MacroGlobalMetadataSnapshot;
import hxhx.macro.MacroState.MacroLocalContextSnapshot;
import hxhx.macro.MacroState.MacroMessageSnapshot;
import hxhx.macro.MacroState.MacroModuleDependencySnapshot;
import hxhx.macro.MacroState.MacroPositionInfo;

/**
	A copy of every request field macros can change (`MacroState.captureRequest`).

	Why
	- When a project-macro pass leaves calls that the loaded plugin does not provide, the request
	  reruns the pass with one plugin for all of them (`Stage3ProjectMacroPlugins`, haxe_ocaml-xc4n6).
	  The rerun must start from the state the first run started from: it must not see the modules,
	  defines, classpaths, resources, hooks, or messages that the discarded run left behind.

	What
	- One field for each `request_reset` field of `MacroState` in
	  `docs/00-project/NATIVE_SERVER_REQUEST_STATE_AUDIT.json`; `MacroState.capturedRequestFields`
	  names them, and a test compares that list with the audit. Collections are copied, so a later
	  change to the live state does not change the copy.
**/
class MacroStateSnapshot {
	public final defines:haxe.ds.StringMap<String>;
	public final compilationDefines:haxe.ds.StringMap<String>;
	public final ocamlModules:haxe.ds.StringMap<String>;
	public final classPaths:Array<String>;
	public final includedModules:Array<String>;
	public final resources:haxe.ds.StringMap<Bytes>;
	public final moduleDependencies:Array<MacroModuleDependencySnapshot>;
	public final globalMetadataRules:Array<MacroGlobalMetadataSnapshot>;
	public final customMetadataEntries:Array<MacroCustomMetadataSnapshot>;
	public final compilerArgs:Array<String>;
	public final stdPaths:Array<String>;
	public final generatedHxDir:String;
	public final generatedHxModules:haxe.ds.StringMap<String>;
	public final buildFieldsByModule:haxe.ds.StringMap<Array<String>>;
	public final buildFieldsPayload:String;
	public final afterTypingHookIds:Array<Int>;
	public final onGenerateHookIds:Array<MacroGenerateHook>;
	public final afterGenerateHookIds:Array<Int>;
	public final onTypeNotFoundHookIds:Array<Int>;
	public final messages:Array<MacroMessageSnapshot>;
	public final compilerVersion:Int;
	public final debugEnabled:Bool;
	public final verboseEnabled:Bool;
	public final optimizeEnabled:Bool;
	public final compilerTargetName:String;
	public final supportsUnicode:Bool;
	public final explicitCurrentPos:Null<MacroPositionInfo>;
	public final explicitLocalContext:Null<MacroLocalContextSnapshot>;
	public final explicitMainExprText:Null<String>;
	public final nextSyntheticLocalTVarId:Int;
	public final localTVarIdsByKey:haxe.ds.StringMap<Int>;
	public final definedModules:Array<ResolvedModule>;
	public final definedModulePaths:Array<String>;
	public final contextUnsupported:Int;
	public final typedExprBodyPlaceholders:Int;

	public function new(fields:{
		defines:haxe.ds.StringMap<String>,
		compilationDefines:haxe.ds.StringMap<String>,
		ocamlModules:haxe.ds.StringMap<String>,
		classPaths:Array<String>,
		includedModules:Array<String>,
		resources:haxe.ds.StringMap<Bytes>,
		moduleDependencies:Array<MacroModuleDependencySnapshot>,
		globalMetadataRules:Array<MacroGlobalMetadataSnapshot>,
		customMetadataEntries:Array<MacroCustomMetadataSnapshot>,
		compilerArgs:Array<String>,
		stdPaths:Array<String>,
		generatedHxDir:String,
		generatedHxModules:haxe.ds.StringMap<String>,
		buildFieldsByModule:haxe.ds.StringMap<Array<String>>,
		buildFieldsPayload:String,
		afterTypingHookIds:Array<Int>,
		onGenerateHookIds:Array<MacroGenerateHook>,
		afterGenerateHookIds:Array<Int>,
		onTypeNotFoundHookIds:Array<Int>,
		messages:Array<MacroMessageSnapshot>,
		compilerVersion:Int,
		debugEnabled:Bool,
		verboseEnabled:Bool,
		optimizeEnabled:Bool,
		compilerTargetName:String,
		supportsUnicode:Bool,
		explicitCurrentPos:Null<MacroPositionInfo>,
		explicitLocalContext:Null<MacroLocalContextSnapshot>,
		explicitMainExprText:Null<String>,
		nextSyntheticLocalTVarId:Int,
		localTVarIdsByKey:haxe.ds.StringMap<Int>,
		definedModules:Array<ResolvedModule>,
		definedModulePaths:Array<String>,
		contextUnsupported:Int,
		typedExprBodyPlaceholders:Int
	}) {
		defines = fields.defines;
		compilationDefines = fields.compilationDefines;
		ocamlModules = fields.ocamlModules;
		classPaths = fields.classPaths;
		includedModules = fields.includedModules;
		resources = fields.resources;
		moduleDependencies = fields.moduleDependencies;
		globalMetadataRules = fields.globalMetadataRules;
		customMetadataEntries = fields.customMetadataEntries;
		compilerArgs = fields.compilerArgs;
		stdPaths = fields.stdPaths;
		generatedHxDir = fields.generatedHxDir;
		generatedHxModules = fields.generatedHxModules;
		buildFieldsByModule = fields.buildFieldsByModule;
		buildFieldsPayload = fields.buildFieldsPayload;
		afterTypingHookIds = fields.afterTypingHookIds;
		onGenerateHookIds = fields.onGenerateHookIds;
		afterGenerateHookIds = fields.afterGenerateHookIds;
		onTypeNotFoundHookIds = fields.onTypeNotFoundHookIds;
		messages = fields.messages;
		compilerVersion = fields.compilerVersion;
		debugEnabled = fields.debugEnabled;
		verboseEnabled = fields.verboseEnabled;
		optimizeEnabled = fields.optimizeEnabled;
		compilerTargetName = fields.compilerTargetName;
		supportsUnicode = fields.supportsUnicode;
		explicitCurrentPos = fields.explicitCurrentPos;
		explicitLocalContext = fields.explicitLocalContext;
		explicitMainExprText = fields.explicitMainExprText;
		nextSyntheticLocalTVarId = fields.nextSyntheticLocalTVarId;
		localTVarIdsByKey = fields.localTVarIdsByKey;
		definedModules = fields.definedModules;
		definedModulePaths = fields.definedModulePaths;
		contextUnsupported = fields.contextUnsupported;
		typedExprBodyPlaceholders = fields.typedExprBodyPlaceholders;
	}
}
