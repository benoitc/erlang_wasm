# The null set the replaced driver started keeps running: wait for it.
until [ -f $HOME/sqlp/out/ll-n0/done ]; do sleep 20; done
