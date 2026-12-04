package main

import rego.v1

# Rules for the Dockerfiles in this repo.
# Run them with:
#   conftest test --parser dockerfile --policy policy api/Dockerfile web/Dockerfile

# Names of earlier build stages, so "FROM builder" is not treated as an image.
stage_names := {lower(instr.Value[2]) |
	some instr in input
	instr.Cmd == "from"
	count(instr.Value) >= 3
	lower(instr.Value[1]) == "as"
}

# Every FROM needs a version tag or a digest.
deny contains msg if {
	some instr in input
	instr.Cmd == "from"
	image := instr.Value[0]
	image != "scratch"
	not lower(image) in stage_names
	not pinned(image)
	msg := sprintf("base image %q has no version tag, pin a version", [image])
}

# ...and the tag can't be "latest".
deny contains msg if {
	some instr in input
	instr.Cmd == "from"
	image := instr.Value[0]
	endswith(image, ":latest")
	msg := sprintf("base image %q uses the latest tag, pin a version", [image])
}

pinned(image) if contains(image, "@")

pinned(image) if {
	parts := split(image, "/")
	contains(parts[count(parts) - 1], ":")
}

# The container must not run as root.
users := [u |
	some instr in input
	instr.Cmd == "user"
	u := instr.Value[0]
]

deny contains msg if {
	count(users) == 0
	msg := "no USER instruction, the container would run as root"
}

deny contains msg if {
	count(users) > 0
	final := users[count(users) - 1]
	final in {"root", "0"}
	msg := sprintf("the last USER is %q, the container would run as root", [final])
}

# COPY does what we need. ADD can also download and unpack things.
deny contains msg if {
	some instr in input
	instr.Cmd == "add"
	msg := "use COPY instead of ADD"
}

# No secrets baked into the image through ENV.
secret_words := {"PASSWORD", "SECRET", "TOKEN", "API_KEY", "PRIVATE_KEY"}

deny contains msg if {
	some instr in input
	instr.Cmd == "env"
	some i, key in instr.Value
	i % 2 == 0
	some word in secret_words
	contains(upper(key), word)
	msg := sprintf("ENV %q looks like a secret, pass secrets at runtime instead", [key])
}
