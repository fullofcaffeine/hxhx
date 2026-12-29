/** A header conversion must check the fresh record before its abstract view hides the fields. */
function verify():Void {
	function check(field:String, value:String, ?options:{?failure:String, ?nested:Bool, ?noHeader:Bool}):Void {
		final failure = options == null ? null : options.failure;
		final nested = options != null && options.nested == true;
		final record = value == "" ? "{weight:23}" : '{weight:23,tags:$value}';
		final element = nested ? '{crate:$record}' : record;
		final destination = nested ? "Load" : "Crate<String>";
		final input = options != null && options.noHeader == true ? "" : "from Packing<T>";
		final source = '
			typedef Packing<T> = {var weight:Int; var $field:Array<T>;}
			abstract Crate<T>(Packing<T>) $input {}
			typedef Shipment = {var crate:Crate<String>;}
			abstract Load(Shipment) from Shipment {}
			class Main {
				static function main() {
					var boxes:Array<$destination> = [$element];
				}
			}';
		var typed:TypedModule;
		try {
			typed = @:privateAccess M14GenericDynamicInferenceTest.typeSource(source, ".", "Main.hx");
		} catch (error:TyperError) {
			if (failure == null || error.message.indexOf(failure) < 0)
				throw error;
			return;
		}
		if (failure != null)
			throw 'accepted invalid $field in $element';
		var observed = false;
		function inspect(expr:TypedExpr):Void {
			final children = expr.getExpressions();
			if (expr.getTag() == Anonymous && expr.getType().getAnonymousFieldNames().indexOf("weight") >= 0) {
				observed = true;
				final names = expr.getType().getAnonymousFieldNames();
				final slot = names.indexOf("tags");
				if ((slot < 0) != (value == "") || children.length != names.length)
					throw "optional omission changed the allocated record";
				if (slot >= 0) {
					final type = expr.getType().getAnonymousFieldTypes()[slot];
					final item = TypedArrayLiteral.elementType(type);
					if (item == null || item.getSemanticKey() != "primitive:String")
						throw "lost the declared element type";
					final child = children[expr.getTexts().indexOf("tags")];
					if (value == "null") {
						if (!child.getType().isNullLiteral())
							throw "explicit null lost its source type";
					} else if (child.getTag() != ArrayDecl || !TyAssignmentCompatibility.sameType(type, child.getType()))
						throw "nested array lost its element type during typed body construction";
				}
			}
			for (child in children)
				inspect(child);
		}
		for (owner in typed.getTypedClasses())
			for (fn in owner.getFunctions())
				for (statement in fn.getBody().getStatements())
					for (expr in statement.getExpressions())
						inspect(expr);
		if (!observed)
			throw "missing record input";
	}
	for (field in ["tags", "?tags"]) {
		check(field, "[]");
		check(field, "null");
		check(field, '["green"]');
		check(field, "[true]", {failure: "Bool"});
		check(field, "[]", {nested: true});
		check(field, "null", {nested: true});
		check(field, "[false]", {failure: "Bool", nested: true});
	}
	check("?tags", "");
	check("tags", "", {failure: "missing object literal field tags"});
	check("tags", "[]", {failure: "array element", noHeader: true});
}
