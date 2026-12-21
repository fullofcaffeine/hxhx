class Shelf<T> {
	public var item:T;

	public function new(value:T)
		item = value;
}

enum Parcel {
	Empty;
	Group(content:Shelf<Parcel>);
}

class Main {
	static function main() {
		final shelf = new Shelf<Parcel>(Empty);
		final wrapped = Group(shelf);
		switch wrapped {
			case Group(found):
				Sys.println(found == shelf);
				Sys.println(found.item == Empty);
			case Empty:
				throw "lost the shelf";
		}
	}
}
