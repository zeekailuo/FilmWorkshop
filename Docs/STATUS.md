# Alpha status · 已知问题

Start with copies of non-critical pictures. Please include the device, OS, build and smallest reproducible steps in issue reports.

| Area | Current limits and planned checks |
| --- | --- |
| Camera | Verify lens transitions, orientation, consecutive shots and reopening on hardware. Temporarily changing film can also change the fixed-default policy. Auto shutter and ISO share an exposure mode. |
| Editor | Split comparison can drift when zoomed or panned. Check the date imprint manually, as its initial text is fixed. RAW decoding controls and scene placement are unfinished. |
| Library | Reimporting a removed copy and purging the older entry may leave archived data. Automatically generated display names can repeat. |
| Accessibility | Large text may truncate library filters and light-table controls. |
| Export | Save or share the generated file before closing the panel. Selecting a preset changes the default. Large bordered TIFF output can require significant temporary storage. Device-specific peak memory and thermals remain unverified. |

建议先用非重要图片的副本试用。已知问题包括放大后分屏边界偏移、日期后背初始值固定、重新导入后归档残留、自动命名重复、辅助功能大字号下布局截断，以及临时换片可能改变默认策略。导出后请确认已经保存。真机连续拍摄与高分辨率导出稳定性仍需验证。

Next priorities are device reliability, accurate comparison geometry, capture-date defaults, archive cleanup and adaptive controls. No delivery dates are promised.
