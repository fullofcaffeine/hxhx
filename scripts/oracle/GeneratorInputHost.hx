#if macro
import haxe.macro.Context;
import haxe.macro.Expr;

/** Connect only the plugin's native transport to the same host services under eval. */
class GeneratorInputHost {
	/** Load the plugin standard library only for eval. The build macro itself needs stock Context. */
	public static function install():Void {
		haxe.macro.Compiler.addClassPath("packages/hxhx-core/macro_plugin_std");
		haxe.macro.Compiler.addGlobalMetadata("haxe.macro.Context.ContextHost", "@:build(GeneratorInputHost.bind())", false, true, false);
	}

	/** Inline the host call at the private extern. Leave hook registration, dispatch and decoding intact. */
	public static function bind():Array<Field> {
		final fields = Context.getBuildFields();
		for (field in fields)
			switch field.kind {
				case FFun(fn) if (field.name == "call"):
					field.access.push(AInline);
					fn.expr = macro return GeneratorInputOracleHxhx.call(request);
				case _:
			}
		return fields;
	}
}
#end
