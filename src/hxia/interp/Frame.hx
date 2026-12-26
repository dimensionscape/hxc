package hxia.interp;

// One activation frame: script locals keyed by cppia var id, plus `this` for member bodies. Script
// values are host values (shared heap, no marshalling), so a value is plain Dynamic. A closure's
// call frame links to the frame it captured (`parent`); local reads and writes fall through the
// chain so a nested function sees and mutates the enclosing scope. cppia var ids are unique per
// top-level function, so fall-through is unambiguous (no shadowing across the chain).
//
// A local lives in a cell. Declaring it again, on the next turn of a loop, makes a new cell, so a
// closure made on an earlier turn keeps the variable it was made with.
class Frame {
	public var locals:Map<Int, Cell>;
	public var thisv:Dynamic;
	public var parent:Null<Frame>;

	public function new(?thisv:Dynamic, ?parent:Frame) {
		this.locals = new Map();
		this.thisv = thisv;
		this.parent = parent;
		if (parent != null && thisv == null)
			this.thisv = parent.thisv;
	}

	// What a closure keeps of the frames it is made in: the cells, as they are now, of the locals it uses
	public function capture(uses:Array<Int>):Frame {
		var f = new Frame(thisv);
		for (id in uses) {
			var c = cell(id);
			if (c != null)
				f.locals.set(id, c);
		}
		return f;
	}

	inline function cell(vId:Int):Null<Cell> {
		var f = this, c = null;
		while (f != null && c == null) {
			c = f.locals.get(vId);
			f = f.parent;
		}
		return c;
	}

	public function get(vId:Int):Dynamic {
		var c = cell(vId);
		return c == null ? null : c.value;
	}

	// A fresh binding (VARDECL/VARDECLI, function arg): always in this frame.
	public inline function declare(vId:Int, v:Dynamic):Void
		locals.set(vId, new Cell(v));

	// An assignment to an existing var: write where it lives in the chain (so a closure
	// mutates a captured local), else this frame.
	public function assign(vId:Int, v:Dynamic):Void {
		var c = cell(vId);
		if (c != null)
			c.value = v;
		else
			declare(vId, v);
	}
}

class Cell {
	public var value:Dynamic;

	public inline function new(value:Dynamic)
		this.value = value;
}
