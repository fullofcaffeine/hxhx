package hxhxmacrointerp;

import haxe.macro.Type;
import hxhxmacrointerp.MacroInterpValue as Value;
import hxhxmacrointerp.MacroInterpUnsupportedError as Unsupported;

/** The VM can call only get and toString. Keep the nominal identity behind
	a private, typed handle. Rebuilding a Type from a name would lose generic
	parameters, private declarations and unification of fresh monomorphs. */
enum CompilerIdentity {
	ClassRef(r:Ref<ClassType>);
	EnumRef(r:Ref<EnumType>);
	AbstractRef(r:Ref<AbstractType>);
	AliasRef(r:Ref<DefType>);
	AnonRef(r:Ref<AnonType>);
	MappedAnonRef(r:Ref<AnonType>);
	MonoRef(r:Ref<Null<Type>>);
	FieldRef(r:Ref<ClassField>);
}

class MacroInterpCompilerRef {
	final identity:CompilerIdentity;
	final project:() -> Value;
	final label:() -> String;

	public final mapFields:Null<(Value->Value)->Value>;

	public function new(identity:CompilerIdentity, project:() -> Value, label:() -> String, ?mapFields:(Value->Value)->Value) {
		this.identity = identity;
		this.project = project;
		this.label = label;
		this.mapFields = mapFields;
	}

	public function get():Value
		return project();

	public function toString():String
		return label();

	/** Map changes field types only. Retain the original declaration even
		through repeated maps, without modifying its compiler-owned fields. */
	public function mappedAnonymous(data:Value):Value {
		final source = switch identity {
			case AnonRef(r) | MappedAnonRef(r): r;
			default: throw new Unsupported("Expected anonymous type handle");
		}
		final isolated = MacroInterpSnapshot.snapshotValue(data);
		return VRef(new MacroInterpCompilerRef(MappedAnonRef(source), () -> MacroInterpSnapshot.snapshotValue(isolated), label));
	}

	@:allow(hxhxmacrointerp.MacroInterpTypeReader)
	static function resolve(v:Value):CompilerIdentity {
		final ref = switch v {
			case VRef(r): Std.downcast(r, MacroInterpCompilerRef);
			default: null;
		}
		if (ref == null)
			throw new Unsupported("Expected compiler declaration handle");
		return ref.identity;
	}
}
