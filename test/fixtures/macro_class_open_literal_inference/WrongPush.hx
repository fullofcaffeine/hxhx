import haxe.macro.Expr;

/** Negative case: pushing an open object literal with a wrong field type into `[]` must still fail at `Array<TypeParamDecl>`. **/
class WrongPush {
	static function accept(params:Array<TypeParamDecl>):Int
		return params.length;

	static function bad():Int {
		var typeParams = [];
		typeParams.push({
			name: 123,
			constraints: [],
			params: []
		});
		return accept(typeParams);
	}

	static function main():Void {}
}
