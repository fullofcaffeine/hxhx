class WrongLambdaArgument {
	static function main() {
		final f = ((a:Int, b:Int) -> a + b).bind("x");
	}
}
