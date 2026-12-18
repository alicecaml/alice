open! Alice_stdlib
open Alice_package_meta
open Alice_hierarchy
open Alice_error
open Alice_io.Read_hierarchy
module File_ops = Alice_io.File_ops
module Builtin_module = Alice_builtin_module

type t =
  { root : Absolute_path.non_root_t
  ; meta : Package_meta.t
  ; contains_exe : bool
  ; contains_lib : bool
  }

let to_dyn { root; meta; contains_exe; contains_lib } =
  Dyn.record
    [ "root", Absolute_path.to_dyn root
    ; "meta", Package_meta.to_dyn meta
    ; "contains_exe", Dyn.bool contains_exe
    ; "contains_lib", Dyn.bool contains_lib
    ]
;;

let equal t { root; meta; contains_exe; contains_lib } =
  Absolute_path.equal t.root root
  && Package_meta.equal t.meta meta
  && Bool.equal t.contains_exe contains_exe
  && Bool.equal t.contains_lib contains_lib
;;

let exe_root_ml = Basename.of_filename "main.ml"
let lib_root_ml = Basename.of_filename "lib.ml"
let src = Basename.of_filename "src"

let create ~root ~meta =
  if not (File_ops.exists root)
  then
    user_exn [ Pp.textf "Directory %S does not exist." (Absolute_path.to_filename root) ];
  if not (File_ops.exists (root / src))
  then
    user_exn
      [ Pp.textf "Directory %S lacks a src directory." (Absolute_path.to_filename root) ];
  let contains_exe = File_ops.exists (root / src / exe_root_ml) in
  let contains_lib = File_ops.exists (root / src / lib_root_ml) in
  { root; meta; contains_exe; contains_lib }
;;

let read_root root =
  let meta = Alice_manifest.read_package_dir ~dir_path:root in
  create ~root ~meta
;;

let root { root; _ } = root
let meta { meta; _ } = meta
let id { meta; _ } = Package_meta.id meta
let name { meta; _ } = Package_meta.name meta
let version { meta; _ } = Package_meta.version meta
let dependencies { meta; _ } = Package_meta.dependencies meta
let dependency_names t = dependencies t |> Dependencies.names
let builtin_modules { meta; _ } = Package_meta.builtin_modules meta
let src_dir_path t = Absolute_path.concat_basename (root t) src
let src_dir_exn t = src_dir_path t |> read_dir_exn
let contains_exe t = t.contains_exe
let contains_lib t = t.contains_lib
let config_script = Basename.of_filename "config.ml"

let config_script_path t =
  let path = Absolute_path.concat_basename (root t) config_script in
  if File_ops.exists path then Some path else None
;;
