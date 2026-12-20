-- Pictures the works agent draws are stored as SVG text, which it writes directly; raster images
-- cannot pass through its output reliably. Clients draw the SVG without scripts or network.
-- Anything that could run code or load from elsewhere is refused here, and again in each client.

alter table public.blocks add column svg text
  check (svg is null or (
    length(svg) <= 60000
    and svg ~* '^\s*<svg[\s>]'
    and regexp_replace(svg, 'xmlns(:xlink)?\s*=\s*"http://www\.w3\.org/[0-9]{4}/(svg|xlink)"', '', 'gi')
        !~* '(<script|<foreignobject|<iframe|<image|<use|<a[\s>]|<style|javascript:|https?:|data:|\son[a-z]+\s*=)'
  ));
