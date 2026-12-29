package hxhxmacrointerp;

import haxe.macro.Printer;
import hxhxmacrointerp.MacroInterpAlloc;
import hxhxmacrointerp.MacroInterpValue as Value;
import hxhxmacrointerp.MacroInterpUnsupportedError as Unsupported;

/** Keep only the indentation preference in the VM. A failed syntax decode
	or print cannot leave a later call inside an unfinished indentation scope. */
function create(args:Array<Value>):Value {
	return switch args {
		case [] | [VNull]: printerValue("\t");
		case [VString(tab)]: printerValue(tab);
		default: throw new Unsupported("Expected a printer indentation string");
	}
}

/** All syntax crosses the same bounded decoder as Context and build results. */
function print(vm:MacroTypedExprInterp, tab:String, name:String, args:Array<Value>):Value {
	final reader = new MacroInterpExprReader(vm);
	final printer = new Printer(tab);
	function expr(value:Value)
		return value.match(VNull) ? null : reader.expr(value);
	// The JS printer leaves literal NUL bytes intact. Escape only printed
	// syntax, preserving an arbitrary separator supplied by the caller.
	function printed(text:String) {
		final result = StringTools.replace(text, "\x00", "\\x00");
		vm.spend(result.length);
		return result;
	}
	final text = switch args {
		case [value] if (name == "printExpr"): printer.printExpr(expr(value));
		case [ct] if (name == "printComplexType"): printer.printComplexType(reader.complexType(ct));
		case [f] if (name == "printField"): printer.printField(reader.field(f));
		case [td] | [td, VNull] if (name == "printTypeDefinition"): printer.printTypeDefinition(td.match(VNull) ? null : reader.typeDefinition(td));
		case [td, VBool(pack)] if (name == "printTypeDefinition"): printer.printTypeDefinition(td.match(VNull) ? null : reader.typeDefinition(td), pack);
		case [path] if (name == "printTypePath"): printer.printTypePath(reader.typePath(path));
		case [meta] if (name == "printMetadata"): printer.printMetadata(reader.metadataEntry(meta));
		case [VArray(exprs, _), VString(sep)] if (name == "printExprs"):
			vm.spend(exprs.length);
			for (_ in 1...exprs.length)
				vm.spend(sep.length);
			return VString([for (value in exprs) printed(printer.printExpr(expr(value)))].join(sep));
		default: throw new Unsupported('Unsupported Printer.$name call');
	}
	return VString(printed(text));
}
