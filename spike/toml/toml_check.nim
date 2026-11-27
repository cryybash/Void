## P4: does parsetoml read Void's config? Prints the parsed TOML as JSON so
## toml_check.py can compare it with Python's tomllib on the same files.
import std/[json, os]
import parsetoml

for path in commandLineParams():
  try:
    let t = parsetoml.parseFile(path)
    echo $parsetoml.toJson(t)
  except CatchableError as e:
    echo "ERROR ", e.msg
