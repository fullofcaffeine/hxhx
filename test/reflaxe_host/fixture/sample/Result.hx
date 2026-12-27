package sample;

/** A value constructor makes the class depend on the emitted enum. */
enum Result {
	Empty;
	Ready(count:Int, message:String);
}
