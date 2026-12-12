(* Minimal Haxe Map runtime for reflaxe.ocaml (WIP).

   Goals (M6):
   - Provide usable baseline semantics for `haxe.ds.Map` specializations
     (StringMap / IntMap / ObjectMap) so we can bootstrap larger codebases
     (eventually including Haxe-in-Haxe).
   - Keep representation simple and reasonably efficient on OCaml 4.13+.

   Notes:
   - Values are stored as `Obj.t` so we can support generic `'v` maps.
   - Each map family wraps its backing table in a 2-field record whose first
     slot holds a unique private identity marker (`string_map_marker`,
     `int_map_marker`, `object_map_marker`, matching `HxType.class_marker` and
     `HxAnon.marker`). This lets runtime inspection (`is_string_map`,
     `is_int_map`, `is_object_map`) distinguish map values from arbitrary
     `Obj.t` blocks without inspecting compiler-generated metadata.
   - For ObjectMap we use physical equality (`==`) to approximate Haxe object
     identity semantics.
   - Managed keys hash their allocation stamp. Opaque keys share one bucket;
     their mutable contents never affect lookup, but operations can be linear.
   - `get` returns a "null-like" value when the key is missing. This matches
     Haxe's `Null<T>` behavior where `get` returns null for missing keys.
*)

let hx_null : Obj.t = HxRuntime.hx_null

let string_map_marker : Obj.t = Obj.repr (ref 0)
let int_map_marker : Obj.t = Obj.repr (ref 0)
let object_map_marker : Obj.t = Obj.repr (ref 0)

(* Keep `'v string_map`, `'v int_map`, and `('k, 'v) obj_map` as type aliases
   over non-parameterized backing records so `'v`/`'k` stay erased just like the
   previous `Hashtbl.t` aliases. Emitted OCaml relies on `get_*` remaining
   polymorphic across boxed `Obj.t` (`Null<Int>`) and unboxed value slots. *)
type string_map_impl = {
  string_map_tag : Obj.t;
  string_tbl : (string, Obj.t) Hashtbl.t;
}
type 'v string_map = string_map_impl

type int_map_impl = {
  int_map_tag : Obj.t;
  int_tbl : (int, Obj.t) Hashtbl.t;
}
type 'v int_map = int_map_impl

module ObjKey = struct
  type t = Obj.t
  let equal (a : t) (b : t) : bool = a == b
  let hash (x : t) : int = HxRuntime.identity_hash x
end

module ObjTbl = Hashtbl.Make (ObjKey)

type obj_map_impl = {
  obj_map_tag : Obj.t;
  obj_tbl : Obj.t ObjTbl.t;
}
type ('k, 'v) obj_map = obj_map_impl

let is_string_map (v : Obj.t) : bool =
  Obj.is_block v && Obj.tag v = 0 && Obj.size v = 2 && Obj.field v 0 == string_map_marker

let is_int_map (v : Obj.t) : bool =
  Obj.is_block v && Obj.tag v = 0 && Obj.size v = 2 && Obj.field v 0 == int_map_marker

let is_object_map (v : Obj.t) : bool =
  Obj.is_block v && Obj.tag v = 0 && Obj.size v = 2 && Obj.field v 0 == object_map_marker

let create_string () : 'v string_map =
  { string_map_tag = string_map_marker; string_tbl = Hashtbl.create 16 }

let create_int () : 'v int_map =
  { int_map_tag = int_map_marker; int_tbl = Hashtbl.create 16 }

let create_object () : ('k, 'v) obj_map =
  { obj_map_tag = object_map_marker; obj_tbl = ObjTbl.create 16 }

let set_string (m : 'v string_map) (key : string) (value : 'v) : unit =
  Hashtbl.replace m.string_tbl key (Obj.repr value)

let set_int (m : 'v int_map) (key : int) (value : 'v) : unit =
  Hashtbl.replace m.int_tbl key (Obj.repr value)

let set_object (m : ('k, 'v) obj_map) (key : 'k) (value : 'v) : unit =
  ObjTbl.replace m.obj_tbl (Obj.repr key) (Obj.repr value)

let get_string (m : 'v string_map) (key : string) : 'v =
  try Obj.obj (Hashtbl.find m.string_tbl key) with Not_found -> Obj.obj hx_null

let get_int (m : 'v int_map) (key : int) : 'v =
  try Obj.obj (Hashtbl.find m.int_tbl key) with Not_found -> Obj.obj hx_null

let get_object (m : ('k, 'v) obj_map) (key : 'k) : 'v =
  try Obj.obj (ObjTbl.find m.obj_tbl (Obj.repr key)) with Not_found -> Obj.obj hx_null

let exists_string (m : 'v string_map) (key : string) : bool =
  Hashtbl.mem m.string_tbl key

let exists_int (m : 'v int_map) (key : int) : bool =
  Hashtbl.mem m.int_tbl key

let exists_object (m : ('k, 'v) obj_map) (key : 'k) : bool =
  ObjTbl.mem m.obj_tbl (Obj.repr key)

let remove_string (m : 'v string_map) (key : string) : bool =
  let had = Hashtbl.mem m.string_tbl key in
  if had then Hashtbl.remove m.string_tbl key else ();
  had

let remove_int (m : 'v int_map) (key : int) : bool =
  let had = Hashtbl.mem m.int_tbl key in
  if had then Hashtbl.remove m.int_tbl key else ();
  had

let remove_object (m : ('k, 'v) obj_map) (key : 'k) : bool =
  let k = Obj.repr key in
  let had = ObjTbl.mem m.obj_tbl k in
  if had then ObjTbl.remove m.obj_tbl k else ();
  had

let clear_string (m : 'v string_map) : unit =
  Hashtbl.clear m.string_tbl

let clear_int (m : 'v int_map) : unit =
  Hashtbl.clear m.int_tbl

let clear_object (m : ('k, 'v) obj_map) : unit =
  ObjTbl.clear m.obj_tbl

let copy_string (m : 'v string_map) : 'v string_map =
  { string_map_tag = string_map_marker; string_tbl = Hashtbl.copy m.string_tbl }

let copy_int (m : 'v int_map) : 'v int_map =
  { int_map_tag = int_map_marker; int_tbl = Hashtbl.copy m.int_tbl }

let copy_object (m : ('k, 'v) obj_map) : ('k, 'v) obj_map =
  { obj_map_tag = object_map_marker; obj_tbl = ObjTbl.copy m.obj_tbl }

let keys_string (m : 'v string_map) : string HxArray.t =
  let out = HxArray.create () in
  Hashtbl.iter (fun k _ -> ignore (HxArray.push out k)) m.string_tbl;
  out

let keys_int (m : 'v int_map) : int HxArray.t =
  let out = HxArray.create () in
  Hashtbl.iter (fun k _ -> ignore (HxArray.push out k)) m.int_tbl;
  out

let keys_object (m : ('k, 'v) obj_map) : 'k HxArray.t =
  let out = HxArray.create () in
  ObjTbl.iter (fun k _ -> ignore (HxArray.push out (Obj.obj k))) m.obj_tbl;
  out

let values_string (m : 'v string_map) : 'v HxArray.t =
  let out = HxArray.create () in
  Hashtbl.iter (fun _ v -> ignore (HxArray.push out (Obj.obj v))) m.string_tbl;
  out

let values_int (m : 'v int_map) : 'v HxArray.t =
  let out = HxArray.create () in
  Hashtbl.iter (fun _ v -> ignore (HxArray.push out (Obj.obj v))) m.int_tbl;
  out

let values_object (m : ('k, 'v) obj_map) : 'v HxArray.t =
  let out = HxArray.create () in
  ObjTbl.iter (fun _ v -> ignore (HxArray.push out (Obj.obj v))) m.obj_tbl;
  out

let pairs_string (m : 'v string_map) : (string * 'v) HxArray.t =
  let out = HxArray.create () in
  Hashtbl.iter (fun k v -> ignore (HxArray.push out (k, (Obj.obj v)))) m.string_tbl;
  out

let pairs_int (m : 'v int_map) : (int * 'v) HxArray.t =
  let out = HxArray.create () in
  Hashtbl.iter (fun k v -> ignore (HxArray.push out (k, (Obj.obj v)))) m.int_tbl;
  out

let pairs_object (m : ('k, 'v) obj_map) : ('k * 'v) HxArray.t =
  let out = HxArray.create () in
  ObjTbl.iter (fun k v -> ignore (HxArray.push out ((Obj.obj k), (Obj.obj v)))) m.obj_tbl;
  out

(* Checked dynamic readers for runtime values inspected across an `Obj.t` boundary
   (for example `Context.makeExpr` in native project-macro plugins). Each helper
   validates the map family's private identity marker before reading. *)
let keys_string_dyn (v : Obj.t) : string HxArray.t =
  if is_string_map v then keys_string (Obj.obj v) else HxArray.create ()

let get_string_dyn (v : Obj.t) (key : string) : Obj.t =
  if is_string_map v then
    try Hashtbl.find ((Obj.obj v : Obj.t string_map).string_tbl) key with Not_found -> hx_null
  else hx_null

let keys_int_dyn (v : Obj.t) : int HxArray.t =
  if is_int_map v then keys_int (Obj.obj v) else HxArray.create ()

let get_int_dyn (v : Obj.t) (key : int) : Obj.t =
  if is_int_map v then
    try Hashtbl.find ((Obj.obj v : Obj.t int_map).int_tbl) key with Not_found -> hx_null
  else hx_null

let keys_object_dyn (v : Obj.t) : Obj.t HxArray.t =
  if is_object_map v then keys_object (Obj.obj v) else HxArray.create ()

let get_object_dyn (v : Obj.t) (key : Obj.t) : Obj.t =
  if is_object_map v then
    try ObjTbl.find ((Obj.obj v : (Obj.t, Obj.t) obj_map).obj_tbl) key with Not_found -> hx_null
  else hx_null

let toString_string (m : 'v string_map) : string =
  "<StringMap size=" ^ string_of_int (Hashtbl.length m.string_tbl) ^ ">"

let toString_int (m : 'v int_map) : string =
  "<IntMap size=" ^ string_of_int (Hashtbl.length m.int_tbl) ^ ">"

let toString_object (m : ('k, 'v) obj_map) : string =
  "<ObjectMap size=" ^ string_of_int (ObjTbl.length m.obj_tbl) ^ ">"
