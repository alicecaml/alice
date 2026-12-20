open! Alice_stdlib
open Alice_package
module Package_base_dir = Build_dir.Package_base_dir

(** A concrete action comprising a stop in a build plan. These
    are the materializations of [Op.t]s. *)
type t =
  | Command of Command.t (** A command that will be run in a child process *)
  | Thunk of (unit -> unit)
  (** A function with a side effect that will be called in the current process. *)

module Builder : sig
  type t

  val create
    :  Package.With_deps.t
    -> Package_base_dir.t
    -> Build_config.t
    -> Config_script.Output.t
    -> t
end

val of_op : Builder.t -> Op.t -> t
