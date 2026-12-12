# elm/compiler#2237: the current directory has been deleted
mkdir gone; cd gone; rmdir ../gone
"$ELM" make Main.elm > ../out.txt 2>&1; echo "exit $?"; cat ../out.txt
