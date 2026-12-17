# Using Plate Splitter — a first run

This walks through the whole job once, in plain language: from opening a picture to having a folder of plate files. Nothing here needs any knowledge of colour management.

**A plate, for this guide, is one greyscale page for one ink** — white means "no ink", black means "all ink".

**Before you start** you need three files:

- a picture (TIFF, PNG or JPEG);
- the profile the picture is already in — your camera or scanner's profile, usually built into the file;
- the profile of the press you are printing on — a CMYK `.icc` file from your printer or RIP.

Only the third one is essential; without it the app assumes a generic CMYK.

## The job in ten steps

1. **Open the picture.** Click **Image…** in the top bar, or drag the file onto the window. The picture appears on the right.

2. **Say what the picture is.** Click **Source ICC…** and pick the profile the image is already in. If you are unsure, skip it — the app will treat the picture as standard screen colour.

3. **Say what you are printing on.** Click **Output ICC…** and pick the press profile. Its name and channel count appear in the **Files** section on the left. This is the single most important choice: it decides the colours and how many inks the job can have.

4. **Choose the kind of separation** in **Separation → Mode**.

   - **CMYK (ICC)** — four plates, the ordinary case.
   - **CMYK + N inks** or **CMYKOGV (7 colour)** — the four process plates plus one plate for each extra ink the profile declares.
   - **RGB channels** — for screen work or special cases; the plates are the red, green and blue channels.

5. **Set the ink count**, if you are using extra inks. Open **Plates and Inks**, type a number beside **Total CMYK+N inks** or use the up and down arrows. **Add ink**, **Remove last** and **Remove all** do exactly what they say; **Names from profile** fills the names from the profile itself; **CMYKOGV preset** sets up orange, green and violet in one click. Each ink's settings box opens when you click its chevron.

6. **Set the plate resolution.** **Plate resolution (native dpi)** in **Separation** fixes the physical size of the plates — 300 or 360 is typical for print. Leave it alone unless you know you need something else.

7. **Press Separate** in the top bar. The plates appear in the strip on the right and in the **Plates and Inks** list, each with a coverage percentage. The top-right **Proof** menu switches the big preview between the **Composite proof** (all plates together, in colour) and any single plate.

8. **Dress the page** — all optional, all in the left panel, and all starting out collapsed:

   - **Page** — let the page fit the image, or pick a standard size such as A4 or ANSI Letter from the **Preset** menu.
   - **Borders** — the margin, the frame, and whether the margin band carries ink.
   - **Border text** — the caption on the page, on any side you choose.
   - **Registration marks** — targets or crop marks in the corners.
   - **Calibration wedge** — the row of tint patches from 0% to 100%, for checking the printed plate.

   Changes show up on the proof straight away. To move something by hand, tick **Edit on proof** beside the Proof menu and drag the frame edge, the caption, the wedge or a mark; the arrow keys nudge the selected item, Shift makes them move further.

9. **Check the plate** by switching **Proof** from the composite to, say, Cyan. What you see is exactly what gets exported.

10. **Export.** Open **Export**, pick TIFF or PNG, tick the resolutions you want (150, 300, 360, 600 and so on — each ticked level writes a whole set of plates), and click **Export plates…**. Choose a folder. When it finishes you have, for every plate, one greyscale file plus a **composite proof** and a `plate-manifest.json` listing what was written.

## Things worth knowing

- **Nothing is lost between launches.** Settings, profile paths, the section order, the zoom, the unit and whether the rulers show are all remembered. **Presets** in the top bar stores named setups; **Preferences ▸ Save Preferences Now** (⌘S) saves and offers to name a preset.
- **Units are only a display choice.** Switch the header's unit menu to Inches and every length reads in inches — the plates themselves never change. Typing `12 mm` works in either unit.
- **Sections can be reordered** with **View ▸ Reorder Sections…**, and folded with the chevrons in their headers. **View ▸ Expand All Sections** opens everything.
- **The rulers** along the proof's top and left show the page in your chosen unit. **View ▸ Hide Rulers** turns them off.

## If something looks wrong

- **A note says the profile transform is unavailable** — the output profile has no usable separation data of its own, so the extra inks were worked out from the CMYK plates instead. The plates are still produced; the note is telling you how.
- **The plates look too dark or too light** — check you loaded the right output profile, and that the rendering **Intent** suits the job (Relative colorimetric is the usual choice for print; Perceptual for photographs).
- **The image is not there when you reopen the app** — the app remembers the path, not the picture. Reopen the file if it has moved.
- **“Cannot be opened because it is from an unidentified developer”** — that is macOS Gatekeeper, not the app. Right-click the app and choose **Open**, or run `xattr -dr com.apple.quarantine "/Applications/Plate Splitter.app"`.

That is the whole workflow. Every other control is a refinement of one of those ten steps.
