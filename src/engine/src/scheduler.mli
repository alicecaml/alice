open! Alice_stdlib
open Alice_package

val run
  :  Build_graph.t
  -> Dependency_graph.Package_with_deps.t
  -> Build_dir.Package_base_dir.t
  -> Build_config.t
  -> Config_script.Output.t
  -> any_dep_built:Built_status.t
  -> Built_status.t
