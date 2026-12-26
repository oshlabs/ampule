# What Dialyzer may say without failing the build.
#
# The toolbox of the tests has commands that are wrong on purpose: some raise, throw or
# exit and never give what they declare, and one gives back what a script cannot hold.
# Dialyzer is right about each of them.
#
# For the commands that add and multiply it reads the body without the types of the
# parameters, so it takes the result for any number where the signature says which.
[
  {"test/support/toolbox.ex", :invalid_contract},
  {"test/support/toolbox.ex", :no_return},
  {"test/support/toolbox.ex", :missing_range},
  {"test/support/toolbox.ex", :improper_list_constr}
]
