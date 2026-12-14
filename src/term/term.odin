/*
Terminal layer: raw mode, alternate screen, key decoding, drawing, resize (spec section 8).

The only package that writes to the terminal. Every string goes through the sanitising rule
(spec section 8.4) before it is written.
*/
package term

