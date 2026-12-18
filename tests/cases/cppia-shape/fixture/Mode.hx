enum abstract Mode(Int) to Int {
	var Off = 0;
	var On = 1;
	var Auto = 2;

	@:op(A > B) static inline function gt(a:Mode, b:Mode):Bool {
		return (a : Int) > (b : Int);
	}

	public inline function next():Mode {
		return cast((this + 1) % 3);
	}

	public inline function label():String {
		return switch (cast this : Mode) {
			case Off: "off";
			case On: "on";
			default: "auto";
		}
	}
}
