{application, skeg_client, [
    {vsn, "0.1.0"},
    {applications, [gleam_erlang,
                    gleam_stdlib,
                    gleeunit]},
    {description, "Gleam client for skeg (binary protocol + RESP3)."},
    {modules, [skeg_client,
               skeg_client@binary,
               skeg_client@resp3,
               skeg_client_ffi,
               skeg_client_test,
               skeg_demo]},
    {registered, []}
]}.
