package report;

/** An initializer must not replace the inherited new(offset:Int) with new(). */
class Inherited extends Tally {
	public final extra:Int = -1;
}
