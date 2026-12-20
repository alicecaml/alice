open! Alice_stdlib
open Alice_package_meta
open Alice_hierarchy
open Alice_error
open Alice_io.Read_hierarchy
module File_ops = Alice_io.File_ops
module Builtin_module = Alice_builtin_module

(** Implement [Package_meta.S] for a type containing a [Package_meta.t] *)
module Make_meta (P : sig
    type t

    val package_meta : t -> Package_meta.t
  end) : Package_meta.S with type t = P.t = struct
  type t = P.t

  let id t = Package_meta.id (P.package_meta t)
  let name t = Package_meta.name (P.package_meta t)
  let version t = Package_meta.version (P.package_meta t)
  let dependencies t = Package_meta.dependencies (P.package_meta t)
  let builtin_modules t = Package_meta.builtin_modules (P.package_meta t)
  let config_script t = Package_meta.config_script (P.package_meta t)
end

module T = struct
  type t =
    { root : Absolute_path.non_root_t
    ; meta : Package_meta.t
    ; contains_exe : bool
    ; contains_lib : bool
    }

  include (
    Make_meta (struct
      type nonrec t = t

      let package_meta t = t.meta
    end) :
      Package_meta.S with type t := t)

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
      user_exn
        [ Pp.textf "Directory %S does not exist." (Absolute_path.to_filename root) ];
    if not (File_ops.exists (root / src))
    then
      user_exn
        [ Pp.textf "Directory %S lacks a src directory." (Absolute_path.to_filename root)
        ];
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
  let dependency_names t = dependencies t |> Dependencies.names
  let src_dir_path t = Absolute_path.concat_basename (root t) src
  let src_dir_exn t = src_dir_path t |> read_dir_exn
  let contains_exe t = t.contains_exe
  let contains_lib t = t.contains_lib
  let config_script_name = Basename.of_filename "config.ml"

  let config_script_path t =
    let path = Absolute_path.concat_basename (root t) config_script_name in
    if File_ops.exists path then Some path else None
  ;;
end

module Dag = struct
  module Package = T
  include Alice_dag.Make (Package_name)

  module Staging = struct
    include Staging

    let add_package t package =
      let name = Package.name package in
      let child_names = Package.dependencies package |> Dependencies.names in
      add_or_panic t name package ~eq:Package.equal ~child_names
    ;;

    let finalize t =
      match finalize t with
      | Ok t -> t
      | Error (`Dangling dangling) ->
        Alice_error.panic
          [ Pp.textf "No package with name: %s" (Package_name.to_string dangling) ]
      | Error (`Cycle cycle) ->
        Alice_error.panic
          ([ Pp.text "Dependency cycle:"; Pp.newline ]
           @ List.concat_map cycle ~f:(fun file ->
             [ Pp.textf " - %s" (Package_name.to_string file); Pp.newline ]))
    ;;
  end

  (* Given a package and one of its dependencies, resolve the dependency to the
     package it refers to. *)
  let load_dependency package dep =
    match Dependency.source dep with
    | Local_directory dir_path ->
      let dep_root =
        match dir_path with
        | `Absolute root -> root
        | `Relative rel_root ->
          Absolute_path.concat_relative_exn (Package.root package) rel_root
      in
      let dep_root =
        match dep_root with
        | `Root _ ->
          user_exn
            [ Pp.textf
                "The package %S would be loaded from the filesystem root directory which \
                 is not allowed."
                (Dependency.name dep |> Package_name.to_string)
            ]
        | `Non_root non_root -> non_root
      in
      let package = Package.read_root dep_root in
      (match Package_name.equal (Dependency.name dep) (Package.name package) with
       | true -> package
       | false ->
         user_exn
           [ Pp.textf
               "The package loaded from %S was expected to be named %S, but got %S \
                instead."
               (Either_path.to_filename dir_path)
               (Dependency.name dep |> Package_name.to_string)
               (Package.name package |> Package_name.to_string)
           ])
  ;;

  (* Returns a list of packages reachable through an initial list of dependency
     packages. The root package should not be in the initial list of
     dependencies. *)
  let transitive_dependency_closure ~root_package initial_deps =
    let rec loop seen to_expand =
      match to_expand with
      | [] -> seen
      | x :: xs ->
        let unseen_x_dep_packages =
          Package.dependencies x
          |> Dependencies.to_list
          |> List.filter_map ~f:(fun dep ->
            let package = load_dependency x dep in
            if Package_id.Map.mem (Package.id package) seen then None else Some package)
        in
        let seen =
          Package_id.Map.add_seq
            (List.to_seq unseen_x_dep_packages
             |> Seq.map ~f:(fun package -> Package.id package, package))
            seen
        in
        let to_expand = unseen_x_dep_packages @ xs in
        loop seen to_expand
    in
    let seen =
      List.map initial_deps ~f:(fun package ->
        let package_id = Package.id package in
        if Package_id.equal package_id (Package.id root_package)
        then
          panic
            [ Pp.textf
                "Root package %S was listed as one of its initial dependencies"
                (Package_id.name_v_version_string package_id)
            ];
        package_id, package)
      |> Package_id.Map.of_list_exn
    in
    Package_id.Map.values (loop seen initial_deps)
  ;;

  let transitive_dependency_closure_regular_deps root_package =
    let deps =
      Package.dependencies root_package
      |> Dependencies.to_list
      |> List.map ~f:(load_dependency root_package)
    in
    transitive_dependency_closure ~root_package deps
  ;;

  let transitive_dependency_closure_config_script_deps root_package =
    let deps =
      Package.meta root_package
      |> Package_meta.config_script
      |> Package_meta.Config_script_meta.dependencies
      |> Dependencies.to_list
      |> List.map ~f:(load_dependency root_package)
    in
    transitive_dependency_closure ~root_package deps
  ;;

  let of_closure closure =
    let staging = List.fold_left closure ~init:Staging.empty ~f:Staging.add_package in
    Staging.finalize staging
  ;;

  let compute ~dep_type package =
    let closure =
      match dep_type with
      | `Regular -> transitive_dependency_closure_regular_deps package
      | `Config_script -> transitive_dependency_closure_config_script_deps package
    in
    of_closure closure
  ;;
end

module With_deps = struct
  type root =
    { package : T.t
    ; dag : T.t Dag.t
    }

  type t =
    | Root of root
    | Dependency of T.t Dag.Node.t

  let compute ~dep_type package =
    let dag = Dag.compute ~dep_type package in
    Root { package; dag }
  ;;

  let of_package = compute ~dep_type:`Regular
  let of_package_config_script = compute ~dep_type:`Config_script

  let package = function
    | Root { package; _ } -> package
    | Dependency node -> Dag.Node.value node
  ;;

  let meta t = T.meta (package t)

  include (
    Make_meta (struct
      type nonrec t = t

      let package_meta = meta
    end) :
      Package_meta.S with type t := t)

  let immediate_dependencies t =
    let nodes =
      match t with
      | Root { dag; _ } -> Dag.roots dag |> List.of_seq
      | Dependency node -> Dag.Node.children node
    in
    List.map nodes ~f:(fun node -> Dependency node)
  ;;

  let exclusive_transitive_dependency_closure t =
    let nodes =
      match t with
      | Root { dag; _ } -> Dag.all_nodes_in_child_first_order dag
      | Dependency node ->
        Dag.Node.transitive_closure_in_child_first_order node ~include_start:false
    in
    List.map nodes ~f:Dag.Node.value
  ;;

  let to_string_graph t =
    let node_to_string node =
      Dag.Node.value node |> T.id |> Package_id.name_v_version_string
    in
    match t with
    | Root { package; dag } ->
      Dag.to_string_graph dag ~node_to_string
      |> String.Map.add
           ~key:(Package_id.name_v_version_string (T.id package))
           ~data:(Dag.roots dag |> Seq.map ~f:node_to_string |> String.Set.of_seq)
    | Dependency node ->
      Dag.Node.transitive_closure_string_graph node ~to_string:node_to_string
  ;;

  let dot t = to_string_graph t |> Alice_graphviz.dot_src_of_string_graph
end

include T

let with_deps t = With_deps.of_package t
let with_config_script_deps t = With_deps.of_package_config_script t
