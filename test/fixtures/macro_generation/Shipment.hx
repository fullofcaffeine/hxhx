enum Route {
	Local;
	Remote(name:String);
	Direct;
}

enum Service {
	Express;
	Standard;
}

typedef Order = {
	final route:Route;
	final service:Service;
}

/** Only the constructor parameter puts the two enum types in scope at the call site. */
class Shipment {
	public final order:Order;

	public function new(order:Order) {
		this.order = order;
	}
}
