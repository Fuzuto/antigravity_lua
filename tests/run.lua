-- Entrypoint for running tests via:
--   nvim --headless -u NONE -i NONE -l tests/run.lua

package.path = "./tests/?.lua;./lua/?.lua;./lua/?/init.lua;" .. package.path
require("test_spec").run()
