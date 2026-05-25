{application, skeg_client, [
    {vsn, "0.1.0"},
    {applications, [gleam_erlang,
                    gleam_stdlib,
                    gleeunit]},
    {description, "Gleam client for skeg (binary protocol + RESP3)."},
    {modules, [skeg_demo]},
    {registered, []}
]}.
