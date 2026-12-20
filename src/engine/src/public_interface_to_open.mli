open! Alice_stdlib
open Alice_package

type t

val to_dyn : t -> Dyn.t
val equal : t -> t -> bool
val of_package_with_deps : Package.With_deps.t -> t
val source_code : t -> string
