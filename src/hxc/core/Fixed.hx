package hxc.core;

// An array nothing writes to: what a field holds when most of its arrays are empty, so that all the empty
// ones can be one shared array (Type.noTypeParams, Ast.noMeta and so on). An Array converts to it for
// free; to change the field, assign a new array. Being an abstract it costs nothing at run time, and a
// push onto it, or passing it where an Array is expected, does not compile.
@:forward(length, copy, filter, indexOf, iterator, keyValueIterator, join, lastIndexOf, map, slice, contains, toString)
abstract Fixed<T>(Array<T>) from Array<T> to Iterable<T> {
	@:arrayAccess inline function get(i:Int):T return this[i];

	// this followed by `o`
	public inline function concat(o:Fixed<T>):Array<T> return this.concat(cast o);

	// `first` followed by this: what `first.concat(array)` is for an Array
	public inline function after(first:Array<T>):Array<T> return first.concat(this);
}
