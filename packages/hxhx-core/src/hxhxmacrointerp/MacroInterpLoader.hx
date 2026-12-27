package hxhxmacrointerp;

import haxe.ds.StringMap;
import haxe.macro.Type;
import hxhxmacrointerp.MacroInterpProgram.typeName;

/** Select declarations once and allocate independent storage for each request.
	For a mixed compiler batch, filter on BaseType.module or pack to leave
	standard library calls with the builtins. Excluded ancestors retain their
	nominal links only. Synthetic module fields and abstract implementations are
	ordinary executable classes, with the typer's original field order. */
class MacroInterpLoader {
	final classes:Array<ClassType> = [];
	final enums:Array<EnumType> = [];
	final selected = new StringMap<Bool>();

	public function new(types:Array<Type>, ?include:BaseType->Bool) {
		function accepts(t:BaseType)
			return include == null || include(t);
		function add(c:ClassType) {
			while (c != null && !selected.exists(typeName(c))) {
				selected.set(typeName(c), true);
				classes.push(c);
				c = c.superClass?.t.get();
				if (c != null && !accepts(c))
					break;
			}
		}
		for (t in types) {
			switch t {
				case TInst(c, _) if (accepts(c.get())):
					add(c.get());
				case TEnum(e, _) if (accepts(e.get())):
					enums.push(e.get());
				case TAbstract(a, _) if (accepts(a.get())):
					final impl = a.get().impl;
					if (impl != null)
						add(impl.get());
				default: // Aliases and structural types have no runtime slots.
			}
		}
	}

	/** Accept onAfterTyping batches. Only the declaration references matter. */
	public static function fromModules(modules:Array<ModuleType>, ?include:BaseType->Bool):MacroInterpLoader {
		return new MacroInterpLoader([
			for (m in modules)
				switch m {
					case TClassDecl(c):
						TInst(c, []);
					case TEnumDecl(e):
						TEnum(e, []);
					case TAbstract(a):
						TAbstract(a, []);
					case TTypeDecl(t):
						TType(t, []);
				}
		], include);
	}

	public function load():MacroInterpProgram {
		final program = new MacroInterpProgram();
		install(program);
		return program;
	}

	/** Extend one live program. registerClass retains its existing static slots
		and initialization state when an ancestor is encountered again. */
	public function install(program:MacroInterpProgram):Void {
		for (e in enums)
			program.registerEnum(e);
		function permitted(t:BaseType)
			return selected.exists(typeName(t));
		for (c in classes)
			program.registerClass(c, permitted);
	}
}
