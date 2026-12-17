Plate Splitter was built using GreenPT's AI chat. GreenPT's usage is billed in electricity directly, and includes estimated carbon emissions that are derived from the grid that the data center processing it. The data centers are powered solely by renewable energy and are only air cooled at the time of this writing. The energy cost reported to me by GreenPT is ~1.5kWh, and ~158g of CO₂e for the time period I prompted this app's creation. GreenPT runs open source models.

I prompted the app's generation just during my trial period over a couple of evenings after work. It was built by prompting the chat with what I wanted it to be able to do, it generating code, and me executing and building that code, reporting back any output/build errors. 

I prompted its generation to avoid returning to the Adobe ecosystem and because all the openly available tools I found online just didn't have the functionality I wanted to prepare color separations for my color alt process photography.

It is a functional and fast 16-bit separation tool that is driven by ICC profiles. It is built to run natively on macOS 13+, but all builds are ad-hoc signed. It has a lot of settings that I found useful, a couple quality-of-life options and has enough flexibility for my workflow. It's possible to save presets and to maintain consistency between different prints. It makes separating channels and registering simple.

I prompted the generation with QTR printing in mind, so the plates are continuous tiffs, defaulting to grey gamma 2.2, and would likely take a little work to use the plates with curves in photoshop or other software.

It is not all encompasing, but it does include RGB, CMYK, CMYKOGV, and CMYK+N icc output profile support, as well as tonal separation splits of the inks with rudimentary handoff curve control. It has limitations that I had the AI describe in the readme file, and it has a basic tutorial that I had the AI generate as well. While AI was used to create this app and its readme/tutorial, it does not use AI in running in any way, it's all based on ICC profiles which are the industry accepted standard for color management.

I have zero interest in maintaining this app outside of my personal use, but given its utility and flexibility I wanted to share it with other hobbyists in the alt process photography space. Use it as you will, download and modify it in accordance with the license. Do not expect any support or updates beyond this initial release. If it stops working, or you can't get it to run, do not ask me for any help.
