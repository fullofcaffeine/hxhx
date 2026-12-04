import backend.cpp.CppMacroExpr;
import backend.cpp.CppTargetCore;
import backend.js.JsExprEmitter;
import backend.source.SourceTargetCommon;
import backend.vm.NekoMacroExprLowering;
import hxhxmacrohost.api.RuntimeMacroExprs;

/** The public runtime parser and each quote adapter retain nested expression grouping. */
class M14SourceParenthesizedMacroTest {
	static function main():Void {
		// Parsing quoted syntax must retain annotations even when their types
		// are incompatible. Checking belongs to later typing, not macro parsing.
		final annotated = RuntimeMacroExprs.parse("(7:String)", null);
		final checked = RuntimeMacroExprs.parse("(cast(7,String))", null);
		if (!annotated.expr.match(EParenthesis({expr: ECheckType({expr: EConst(CInt("7", _))}, TPath({name: "String"}))}))
			|| !checked.expr.match(EParenthesis({expr: ECast({expr: EConst(CInt("7", _))}, TPath({name: "String"}))})))
			throw "runtime macro parsing confused a source annotation with a checked cast";
		final sources = ["((value))", "(value = 3)", "((value = 3))", "(1 + 2) * 3", "(value) = 4"];
		final expected = sys.io.File.getContent("test/oracle/source_parenthesized_seed/syntax.stdout");
		final actual = [
			for (source in sources)
				@:privateAccess M14SourceParenthesizedSyntaxTest.shape(RuntimeMacroExprs.parse(source, null))
		].join("\n") + "\n";
		if (actual != expected)
			throw "public runtime macro parser changed parentheses: " + actual;
		final parsed = HxParser.parseCompleteExprText("((value = 3))");
		final lowered = MacroReificationLowering.lowerExpression(parsed, [], "Main.hx", HxPos.unknown(), _ -> TyType.unknown(), false);
		final outputs = [
			CppMacroExpr.macroExpr(parsed, []), @:privateAccess
			CppTargetCore.macroExprText(parsed, []),
			TypedBodyFingerprint.exactExpression(lowered),
			NekoMacroExprLowering.render(parsed, [], _ -> "unused", null), @:privateAccess
			SourceTargetCommon.pythonMacroExpr(parsed, []), @:privateAccess
			SourceTargetCommon.phpMacroExpr(parsed, [])
		];
		for (index in 0...outputs.length)
			if (outputs[index].split("EParenthesis").length != 3 || outputs[index].indexOf("__hxhx_parenthesized") >= 0)
				throw "quote adapter changed nested parentheses: " + index + ": " + outputs[index];
		var jsRejected = false;
		try {
			JsExprEmitter.emit(EMacroExpr(parsed, []), null);
		} catch (error:haxe.Exception) {
			jsRejected = error.message.indexOf("[js-native:unsupported_expr] kind=EMacroExpr") >= 0;
		}
		if (!jsRejected)
			throw "JavaScript emitter accepted an unlowered macro quotation";
		Sys.println("SOURCE_PARENTHESIZED_MACRO:PASS");
	}
}
