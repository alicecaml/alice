open! Alice_stdlib
open Alice_hierarchy
open Alice_package
open Alice_ocaml_toolchain
open Alice_error
module Log = Alice_log
module File_ops = Alice_io.File_ops
module Builtin_module = Alice_builtin_module
module Package_base_dir = Build_dir.Package_base_dir
module Gen_file = Op.Gen_file
module Src_file = Op.Src_file

type t =
  | Command of Command.t
  | Thunk of (unit -> unit)

module Builder = struct
  type compile_args =
    { builtin_modules : string list
    ; lsp_only : string list
    ; non_lsp_only : string list
    ; stop_after_typing : string list
    }

  type dep_args =
    { ocaml_archive_files : string list
    ; include_ : string list
    ; open_ : string list
    }

  type dirs =
    { private_ : Absolute_path.non_root_t
    ; public : Absolute_path.non_root_t
    ; public_for_lsp : Absolute_path.non_root_t
    ; executable : Absolute_path.non_root_t
    }

  (** All the information necessary to compute a build command from a
      [Typed_op.t]. Commands are generated in the context of building artifacts
      of a single package and it's assumed that all the package's dependencies
      have already been built when building the current package. *)
  type t =
    { package_with_deps : Package.With_deps.t
    ; package_base_dir : Package_base_dir.t
    ; build_config : Build_config.t
    ; compile_args : compile_args
    ; dep_args : dep_args
    ; dirs : dirs
    ; dep_closure_builtin_modules : Builtin_module.Set.t
    ; custom_linker_args_for_bytecode_backend : string list lazy_t
    ; linker_args_from_config_script_output : string list
    }

  let create
        package_with_deps
        package_base_dir
        (build_config : Build_config.t)
        (config_script_output : Config_script.Output.t)
    =
    let package = Package.With_deps.package package_with_deps in
    let transitive_dep_libs =
      Package.With_deps.exclusive_transitive_dependency_closure package_with_deps
    in
    let get_package_base_dir package =
      let build_dir = Package_base_dir.build_dir package_base_dir in
      Build_dir.package_base_dir_of_build_config
        build_dir
        (Package.id package)
        build_config
    in
    let package_pack =
      Op.Pack.create (Package.name package) build_config.compiler_backend
    in
    let dep_args =
      let ocaml_archive_files =
        List.map transitive_dep_libs ~f:(fun dep_lib ->
          let public = get_package_base_dir dep_lib |> Package_base_dir.public_dir in
          let archive =
            Gen_file.lib_ocaml_archive_file build_config.compiler_backend |> Gen_file.path
          in
          Absolute_path.to_filename (public / archive))
      in
      let immediate_dep_libs =
        Package.With_deps.immediate_dependencies package_with_deps
      in
      let open_ =
        List.concat_map immediate_dep_libs ~f:(fun dep_lib ->
          let module_name =
            Package.With_deps.name dep_lib |> Module_name.public_interface_to_open
          in
          [ "-open"; Module_name.to_string_uppercase_first_letter module_name ])
      in
      let include_ =
        List.concat_map transitive_dep_libs ~f:(fun dep_lib ->
          let public = get_package_base_dir dep_lib |> Package_base_dir.public_dir in
          [ "-I"; Absolute_path.to_filename public ])
      in
      { ocaml_archive_files; open_; include_ }
    in
    let dirs : dirs =
      let private_ = Package_base_dir.private_dir package_base_dir in
      let public = Package_base_dir.public_dir package_base_dir in
      let public_for_lsp = Package_base_dir.public_for_lsp_dir package_base_dir in
      let executable = Package_base_dir.executable_dir package_base_dir in
      { private_; public; public_for_lsp; executable }
    in
    let compile_args =
      let builtin_modules =
        Package.With_deps.builtin_modules package_with_deps
        |> Builtin_module.Set.to_list
        |> List.concat_map ~f:(fun builtin_module ->
          [ "-I"; sprintf "+%s" (Builtin_module.to_string builtin_module) ])
      in
      let lsp_only =
        [ (* Open this package's own internal module pack so modules with the same name
             as the package are still visible when generating a different (and largely
             unrelated!) module also named after the package. *)
          "-open"
        ; Module_name.internal_modules (Package.name package)
          |> Module_name.to_string_uppercase_first_letter
        ; (* The package's own public directory must be part of the search
         path so its internal module package can be opened. *)
          "-I"
        ; Absolute_path.to_filename dirs.public
        ]
      in
      let non_lsp_only =
        [ "-I"
        ; Absolute_path.to_filename dirs.private_
        ; "-for-pack"
        ; Op.Pack.module_name package_pack |> Module_name.to_string_uppercase_first_letter
        ]
      in
      let stop_after_typing = [ "-stop-after"; "typing" ] in
      { builtin_modules; lsp_only; non_lsp_only; stop_after_typing }
    in
    let dep_closure_builtin_modules =
      List.fold_left
        transitive_dep_libs
        ~init:(Package.builtin_modules package)
        ~f:(fun acc dep -> Builtin_module.Set.union acc (Package.builtin_modules dep))
    in
    let package_has_c_code package =
      let src_dir = Package.src_dir_exn package in
      List.exists src_dir.contents ~f:(fun (file : File_non_root.t) ->
        Absolute_path.has_extension file.path ~ext:".c")
    in
    let custom_linker_args_for_bytecode_backend =
      lazy
        (match build_config.compiler_backend with
         | Native -> []
         | Bytecode ->
           (* Bytecode executables must be linked with "-custom" if there is
              any C code in the package or among the transitive closure of the
              package's dependencies. *)
           let c_code_in_transitive_closure =
             List.exists (package :: transitive_dep_libs) ~f:package_has_c_code
           in
           if c_code_in_transitive_closure then [ "-custom" ] else [])
    in
    let linker_args_from_config_script_output =
      List.concat_map config_script_output.c_linker_args ~f:(fun c_linker_arg ->
        [ "-cclib"; c_linker_arg ])
    in
    { package_with_deps
    ; package_base_dir
    ; build_config
    ; dep_args
    ; compile_args
    ; dirs
    ; dep_closure_builtin_modules
    ; custom_linker_args_for_bytecode_backend
    ; linker_args_from_config_script_output
    }
  ;;

  let gen_file_absolute_filename t gen_file =
    Package_base_dir.gen_file t.package_base_dir gen_file |> Absolute_path.to_filename
  ;;

  let ocaml_compiler_command t args =
    let args =
      Profile.ocaml_compiler_args t.build_config.profile t.build_config.compiler_backend
      @ args
    in
    Ocaml_toolchain.compiler_command
      t.build_config.compiler_backend
      t.build_config.ocaml_toolchain
      ~args
  ;;

  let op_action t op =
    match (op : Op.t) with
    | Compile_ocaml_source { source_input; compiled_object_output; stop_after_typing; _ }
      ->
      let stop_after_typing_args =
        if stop_after_typing then t.compile_args.stop_after_typing else []
      in
      let lsp_output_args =
        match Gen_file.out_dir compiled_object_output with
        | Public_for_lsp ->
          t.compile_args.lsp_only
          @ [ (* Include the public_for_lsp directory in the search path so packages
               with a lib.mli file can have their <package>.cmx file compiled
               against an already-existing <package>.cmi file in public_for_lsp. *)
              "-I"
            ; Absolute_path.to_filename t.dirs.public_for_lsp
            ]
        | _ -> t.compile_args.non_lsp_only
      in
      Command
        (ocaml_compiler_command
           t
           (t.dep_args.include_
            @ t.dep_args.open_
            @ lsp_output_args
            @ stop_after_typing_args
            @ t.compile_args.builtin_modules
            @ [ "-c"
              ; "-bin-annot" (* Needed for LSP *)
              ; "-o"
              ; gen_file_absolute_filename t compiled_object_output
              ; "-impl"
              ; Absolute_path.to_filename @@ Src_file.to_path_ml source_input
              ]))
    | Compile_ocaml_interface
        { interface_input; compiled_interface_output; stop_after_typing; _ } ->
      let stop_after_typing_args =
        if stop_after_typing then t.compile_args.stop_after_typing else []
      in
      let lsp_output_args =
        match Op.Gen_file.out_dir compiled_interface_output with
        | Public_for_lsp -> t.compile_args.lsp_only
        | _ -> t.compile_args.non_lsp_only
      in
      Command
        (ocaml_compiler_command
           t
           (t.dep_args.include_
            @ t.dep_args.open_
            @ stop_after_typing_args
            @ lsp_output_args
            @ t.compile_args.builtin_modules
            @ [ "-c"
              ; "-bin-annot" (* Needed for LSP *)
              ; "-o"
              ; gen_file_absolute_filename t compiled_interface_output
              ; "-intf"
              ; Absolute_path.to_filename @@ Src_file.to_path_mli interface_input
              ]))
    | Compile_c_source { source_input; object_output } ->
      (* Arguments to tell the OCaml compiler to tell the C compiler (which
         it invokes) to put the compiled object file at the expected path: *)
      let output_args =
        [ "-ccopt"; "-o"; "-ccopt"; gen_file_absolute_filename t object_output ]
      in
      Command
        (ocaml_compiler_command
           t
           ([ Absolute_path.to_filename @@ Src_file.to_path_c source_input ] @ output_args))
    | Pack_library { compiled_object_inputs; pack; _ } ->
      let package_pack =
        Op.Pack.create
          (Package.With_deps.name t.package_with_deps)
          t.build_config.compiler_backend
      in
      if not (Op.Pack.equal pack package_pack)
      then
        panic
          [ Pp.textf
              "Tried to generate pack module for package %S but we're currently building \
               a different package (%S)."
              (Package_name.to_string @@ Op.Pack.package_name pack)
              (Package_name.to_string @@ Op.Pack.package_name package_pack)
          ];
      Command
        (ocaml_compiler_command
           t
           (List.map compiled_object_inputs ~f:(gen_file_absolute_filename t)
            @ [ "-pack"
              ; "-o"
              ; gen_file_absolute_filename t (Op.Pack.compiled_ocaml_object_file pack)
              ]))
    | Generate_public_interface_to_open { ml_output } ->
      let output_path = Package_base_dir.gen_file t.package_base_dir ml_output in
      let public_interface_to_open =
        Public_interface_to_open.of_package_with_deps t.package_with_deps
      in
      Thunk
        (fun () ->
          Log.debug
            [ Pp.textf
                "Generating public interface source file: %s"
                (Absolute_path.to_filename output_path)
            ];
          File_ops.write_text_file
            output_path
            (Public_interface_to_open.source_code public_interface_to_open))
    | Compile_public_interface_to_open
        { generated_source_input; compiled_object_output; _ } ->
      let impl =
        Package_base_dir.generated_src_dir t.package_base_dir
        / Gen_file.path generated_source_input
      in
      Command
        (ocaml_compiler_command
           t
           [ "-I"
           ; Absolute_path.to_filename t.dirs.public
           ; "-c"
           ; "-o"
           ; gen_file_absolute_filename t compiled_object_output
           ; "-impl"
           ; Absolute_path.to_filename impl
           ])
    | Link_library { compiled_object_inputs; ocaml_archive_output; compiled_c_inputs; _ }
      ->
      Command
        (ocaml_compiler_command
           t
           (t.dep_args.include_
            @ List.map compiled_c_inputs ~f:(gen_file_absolute_filename t)
            @ List.map compiled_object_inputs ~f:(gen_file_absolute_filename t)
            @ t.linker_args_from_config_script_output
            @ [ "-a"
              ; "-o"
              ; Absolute_path.to_filename
                @@ (t.dirs.public / Gen_file.path ocaml_archive_output)
              ]))
    | Link_executable { compiled_object_inputs; exe_output; compiled_c_inputs } ->
      let builtin_module_args =
        Builtin_module.Set.to_list t.dep_closure_builtin_modules
        |> List.map ~f:(fun builtin_module ->
          Ocaml_toolchain.builtin_module_ocaml_archive
            t.build_config.ocaml_toolchain
            t.build_config.compiler_backend
            builtin_module
          |> Absolute_path.to_filename)
      in
      Command
        (ocaml_compiler_command
           t
           (Lazy.force t.custom_linker_args_for_bytecode_backend
            @ builtin_module_args
            @ t.dep_args.ocaml_archive_files
            @ List.map compiled_c_inputs ~f:(gen_file_absolute_filename t)
            @ List.map compiled_object_inputs ~f:(gen_file_absolute_filename t)
            @ t.linker_args_from_config_script_output
            @ [ "-o"
              ; Absolute_path.to_filename @@ (t.dirs.executable / Gen_file.path exe_output)
              ]))
  ;;
end

let of_op = Builder.op_action
