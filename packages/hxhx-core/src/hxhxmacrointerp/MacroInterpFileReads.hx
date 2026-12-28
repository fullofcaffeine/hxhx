package hxhxmacrointerp;

import haxe.io.Bytes;
import hxhxmacrointerp.MacroInterpControl.ThrowSignal;
import hxhxmacrointerp.MacroInterpUnsupportedError as Unsupported;
import hxhxmacrointerp.MacroInterpValue as Value;
import hxhxmacrointerp.MacroTypedExprInterp as VM;

/** Request-owned capabilities. Results belong to the provider until the
	interpreter has charged for them and copied them into VM values. */
typedef MacroInterpFileReads = {
	final exists:String->Bool;
	final isDirectory:String->Bool;
	final fullPath:String->String;
	final readDirectory:String->Array<String>;
	final getContent:String->String;
	final getBytes:String->Bytes;
}

/** Match the entire qualified owner and method at static lookup. No write
	or stream operation can be obtained, even as a first-class function. */
function lookup(owner:String, field:String):Value {
	final key = owner + "." + field;
	return switch [owner.split("."), field] {
		case [["sys", "FileSystem"], "exists"]: bind(key, (f, p) -> f.exists(p), (_, b) -> VBool(b));
		case [["sys", "FileSystem"], "isDirectory"]: bind(key, (f, p) -> f.isDirectory(p), (_, b) -> VBool(b));
		case [["sys", "FileSystem"], "fullPath"]: bind(key, (f, p) -> f.fullPath(p), stringValue);
		case [["sys", "FileSystem"], "readDirectory"]: bind(key, (f, p) -> f.readDirectory(p), (vm, names) -> {
				vm.spend(names.length);
				return VArray([for (name in names) stringValue(vm, name)]);
			});
		case [["sys", "io", "File"], "getContent"]: bind(key, (f, p) -> f.getContent(p), stringValue);
		case [["sys", "io", "File"], "getBytes"]: bind(key, (f, p) -> f.getBytes(p), (vm, bytes) -> {
				vm.spend(bytes.length);
				return VBytes(bytes.sub(0, bytes.length));
			});
		default: throw new Unsupported('Unregistered static $key');
	}
}

private function stringValue(vm:VM, s:String):Value {
	vm.spend(s.length);
	return VString(s);
}

/** Only failures of the actual read become catchable macro exceptions.
	Neither provider internals nor host stack traces cross the boundary.
	Missing capabilities and budget failures remain interpreter errors. */
private function bind<T>(key:String, read:(MacroInterpFileReads, String) -> T, encode:(VM, T) -> Value):Value {
	return VNative(key, (vm, args) -> {
		final path = switch args {
			case [VString(p)]: p;
			default: throw new Unsupported('Expected one path for $key');
		}
		vm.spend(path.length);
		final host = vm.host ?? throw new Unsupported('$key requires a macro host');
		final files = host.fileReads();
		final outcome:haxe.ds.Option<T> = try Some(read(files, path)) catch (_:haxe.Exception) None;
		return switch outcome {
			case Some(result) if (result != null): encode(vm, result);
			default: throw ThrowSignal(VString('$key failed for "$path"'));
		};
	});
}
