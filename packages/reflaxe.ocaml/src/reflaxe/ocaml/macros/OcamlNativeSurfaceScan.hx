package reflaxe.ocaml.macros;

#if (macro || reflaxe_host)
import haxe.macro.Type;
import reflaxe.ocaml.macros.OcamlNativeSurfaceQuery.NativeSurfaceCapture;

/**
	Checks expressions from one already-decoded compiler field body.

	A class reference denotes that final class's static type surface. Repeated
	class references can reuse a completed result within this body, until any
	query observes a lazy type, monomorph, or unknown declaration. The query
	notifies this owner before a later result can use the old entry. Diagnostics
	remain owned by the caller and run at every expression, including cache hits.
	Completed typedef and abstract bodies share this lifetime, with exact depth
	and mask keys. Their actual arguments are still visited before every lookup.

	Create a fresh scan after each field.expr() call. Between find calls the caller
	may only traverse that decoded AST and report diagnostics. Strict checking can
	force types independently, so its caller must disable reuse. Never keep
	this object across field reads, typing callbacks, compiler requests, or builds.
	Discard the scan if a query throws; callers must not resume a failed body scan.
	The capture callback stays deferred until the first actual native-type check.
**/
class OcamlNativeSurfaceScan {
	static inline final DEPTH = 16;

	final getCapture:Void->NativeSurfaceCapture;
	final allowReuse:Bool;
	final completedClasses:Map<String, Int> = [];
	final completedModules:Map<String, Int> = [];
	final completedBodies:Map<String, Int> = [];
	var methodParameters:Null<Array<TypeParameter>> = null;
	var query:Null<OcamlNativeSurfaceQuery>;
	var expressionBarrier = false;

	/** Counts for this body, retained across invalidation for progress diagnostics. */
	public var classHits(default, null) = 0;

	public var classQueries(default, null) = 0;

	public function new(getCapture:Void->NativeSurfaceCapture, allowReuse:Bool) {
		this.getCapture = getCapture;
		this.allowReuse = allowReuse;
	}

	/** Sets the enclosing field's already-observed formal parameters for subsequent expressions. */
	public function setMethodParameters(parameters:Null<Array<TypeParameter>>):Void {
		methodParameters = (parameters != null && parameters.length > 0) ? parameters : null;
		final current = query;
		if (current != null)
			current.setMethodParameters(methodParameters);
	}

	/** Discards completed results before any caller-supplied callback can perform type work. */
	public function invalidate():Void {
		completedClasses.clear();
		completedModules.clear();
		completedBodies.clear();
		expressionBarrier = true;
	}

	function getQuery():OcamlNativeSurfaceQuery {
		var current = query;
		if (current == null) {
			current = new OcamlNativeSurfaceQuery(getCapture(), invalidate);
			current.setMethodParameters(methodParameters);
			query = current;
		}
		return current;
	}

	/** Queries the result type and the same expression-owned types as the ordered validator. */
	public function find(expression:TypedExpr, requested:Int):Int {
		if (requested == 0)
			return 0;
		expressionBarrier = false;
		final current = getQuery();
		var classKey:Null<String> = null;
		var moduleKey:Null<String> = null;
		if (allowReuse) {
			switch expression.expr {
				case TTypeExpr(TClassDecl(_)):
					final identity = current.capturedClassIdentity(expression);
					if (identity == null) {
						invalidate();
					} else {
						classKey = identity + ":" + DEPTH + ":" + requested;
						final previous = completedClasses.get(classKey);
						if (previous != null) {
							classHits++;
							return previous;
						}
						classQueries++;
					}
				case TTypeExpr(TEnumDecl(_)) | TTypeExpr(TAbstract(_)):
					final identity = current.capturedModuleIdentity(expression);
					if (identity == null) {
						invalidate();
					} else {
						moduleKey = identity + ":" + DEPTH + ":" + requested;
						final previous = completedModules.get(moduleKey);
						if (previous != null)
							return previous;
					}
				case _:
			}
		}
		var found = allowReuse ? current.findBodyExpression(expression, DEPTH, requested,
			completedBodies) : current.findExpression(expression, DEPTH, requested);
		final remaining = requested & ~found;
		if (remaining != 0) {
			found |= switch expression.expr {
				case TTypeExpr(moduleType): current.findBodyModule(moduleType, allowReuse && !expressionBarrier) & remaining;
				case TVar(variable, _): findExpressionOwnedType(current, variable.t, remaining);
				case TFunction(fn):
					var arguments = 0;
					for (argument in fn.args) {
						arguments |= findExpressionOwnedType(current, argument.v.t, remaining & ~arguments);
						if (arguments == remaining)
							break;
					}
					arguments;
				case _: 0;
			};
		}
		if (classKey != null && !expressionBarrier)
			completedClasses.set(classKey, found);
		if (moduleKey != null && !expressionBarrier)
			completedModules.set(moduleKey, found);
		return found;
	}

	/** Applies the same reuse and nominal-path permissions to expression-owned variable and function argument types. */
	function findExpressionOwnedType(current:OcamlNativeSurfaceQuery, type:Type, requested:Int):Int {
		return allowReuse ? current.findBodyExpressionType(type, DEPTH, requested, !expressionBarrier, completedBodies) : current.find(type, DEPTH, requested);
	}
}
#end
