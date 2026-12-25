/** Module-level functions returning Null<Bool> across early and tail returns. */
function classify(values:Array<Int>, target:Int):Null<Bool> {
	if (values == null)
		return null;
	if (values.length == 0)
		return false;
	for (v in values) {
		if (v == target)
			return true;
	}
	return false;
}

function checkThreshold(values:Array<Int>, minLen:Int):Null<Bool> {
	if (values == null)
		return null;
	return values.length >= minLen;
}

function tailTrue(flag:Int):Null<Bool> {
	if (flag == 0)
		return null;
	if (flag < 0)
		return false;
	return true;
}

function tailNull(flag:Int):Null<Bool> {
	if (flag > 0)
		return true;
	if (flag < 0)
		return false;
	return null;
}

function recursiveCheck(values:Array<Int>, index:Int):Null<Bool> {
	if (values == null)
		return null;
	if (index >= values.length)
		return false;
	if (values[index] == 42)
		return true;
	return recursiveCheck(values, index + 1);
}

function conditionalBranch(x:Int):Null<Bool> {
	if (x == 0)
		return null;
	else if (x > 0)
		return true;
	else
		return false;
}

function straightFalse():Null<Bool> {
	return false;
}

function straightTrue():Null<Bool> {
	return true;
}

function straightNull():Null<Bool> {
	return null;
}

function straightExpr(values:Array<Int>):Null<Bool> {
	return values.length > 0;
}

function ternaryNullBool(x:Int):Null<Bool> {
	return x == 0 ? null : x > 0;
}

private function privateCheck(x:Int):Null<Bool> {
	if (x == 0)
		return null;
	if (x > 0)
		return true;
	return false;
}

function viaPrivate(x:Int):Null<Bool> {
	return privateCheck(x);
}
