import haxe.macro.Expr;

/** Negative case: an open object literal returned from `Array.map` with a wrong field type must fail. **/
class WrongReturn {
	static function bad(fields:Array<Field>):Array<FunctionArg> {
		return fields.map(function(field) {
			return {
				name: 123,
				type: null,
				opt: false,
				value: null,
				meta: []
			};
		});
	}

	static function main():Void {}
}
