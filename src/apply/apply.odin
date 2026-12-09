/*
Runs a plan on disk: mkdir, create, copy, move, trash (spec section 7).

Never overwrites: O_EXCL for new files, renameat2 with RENAME_NOREPLACE for moves.
Never unlinks user data: deletes go to the freedesktop trash.
*/
package apply
