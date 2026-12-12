const zss = @import("zss.zig");
const groups = zss.values.groups;
const Ast = zss.syntax.Ast;
const CascadedValues = zss.CascadedValues;
const Declarations = zss.Declarations;
const Environment = zss.Environment;
const Importance = Declarations.Importance;
const SourceCode = zss.syntax.SourceCode;
const Urls = zss.values.parse.Urls;
const ValueContext = zss.values.parse.Context;

const std = @import("std");
const Allocator = std.mem.Allocator;
const ArenaAllocator = std.heap.ArenaAllocator;

pub const parse = @import("property/parse.zig");

comptime {
    if (@import("builtin").is_test) {
        _ = parse;
    }
}

pub const Property = enum {
    all,

    display,
    position,
    float,
    clear,
    @"z-index",
    overflow,
    @"overflow-x",
    @"overflow-y",
    opacity,
    @"box-shadow",
    @"text-shadow",
    @"counter-reset",
    @"counter-increment",
    @"counter-set",
    @"list-style-position",
    @"list-style-image",
    transform,
    translate,
    rotate,
    scale,
    @"transform-origin",
    @"transform-box",
    @"object-fit",
    @"object-position",
    @"clip-path",
    @"-webkit-clip-path",
    @"box-sizing",
    @"aspect-ratio",
    @"container-type",
    @"content-visibility",
    isolation,
    @"text-overflow",
    @"stop-color",
    @"stop-opacity",
    @"will-change",
    @"mix-blend-mode",
    filter,
    @"scrollbar-gutter",
    @"scrollbar-width",
    appearance,
    @"-webkit-appearance",
    @"-webkit-box-orient",
    @"-webkit-box-direction",
    @"-webkit-box-pack",
    @"-webkit-box-align",
    @"-webkit-box-flex",
    @"-webkit-box-ordinal-group",
    @"-webkit-line-clamp",
    contain,
    @"contain-intrinsic-width",
    @"contain-intrinsic-height",
    @"contain-intrinsic-block-size",
    @"contain-intrinsic-inline-size",
    @"contain-intrinsic-size",
    @"container-name",
    container,
    width,
    @"min-width",
    @"max-width",
    height,
    @"min-height",
    @"max-height",
    // The flow-relative sizing properties (CSS Logical Properties 1 §3), mapped as
    // the other logical properties are: horizontal writing mode, so the inline
    // size is the width.
    @"inline-size",
    @"min-inline-size",
    @"max-inline-size",
    @"block-size",
    @"min-block-size",
    @"max-block-size",
    @"padding-left",
    @"padding-right",
    @"padding-top",
    @"padding-bottom",
    padding,
    // Logical-edge aliases (LTR-only mapping to physical sides). Tailwind's
    // ps-X / pe-X classes emit these directly; without them every modern
    // utility-CSS site loses left/right padding on most layout primitives.
    // Block-axis equivalents map to top/bottom.
    @"padding-inline-start",
    @"padding-inline-end",
    @"padding-block-start",
    @"padding-block-end",
    @"padding-inline",
    @"padding-block",
    @"border-left-width",
    @"border-right-width",
    @"border-top-width",
    @"border-bottom-width",
    @"border-width",
    @"margin-left",
    @"margin-right",
    @"margin-top",
    @"margin-bottom",
    margin,
    // Logical-edge aliases (LTR-only mapping to physical sides). Tailwind's
    // ms-X / me-X classes emit these.
    @"margin-inline-start",
    @"margin-inline-end",
    @"margin-block-start",
    @"margin-block-end",
    @"margin-inline",
    @"margin-block",
    left,
    right,
    top,
    bottom,
    inset,
    @"inset-inline-start",
    @"inset-inline-end",
    @"inset-block-start",
    @"inset-block-end",
    @"inset-inline",
    @"inset-block",
    @"border-left-color",
    @"border-right-color",
    @"border-top-color",
    @"border-bottom-color",
    @"border-color",
    @"border-left-style",
    @"border-right-style",
    @"border-top-style",
    @"border-bottom-style",
    @"border-style",
    @"border-radius",
    @"border-top-left-radius",
    @"border-top-right-radius",
    @"border-bottom-right-radius",
    @"border-bottom-left-radius",
    // Logical border properties (CSS Logical 1 §4.4, §4.5; horizontal-tb, ltr) and
    // `text-decoration-line`.
    @"border-block-start-width",
    @"border-block-start-style",
    @"border-block-start-color",
    @"border-block-start",
    @"border-block-end-width",
    @"border-block-end-style",
    @"border-block-end-color",
    @"border-block-end",
    @"border-inline-start-width",
    @"border-inline-start-style",
    @"border-inline-start-color",
    @"border-inline-start",
    @"border-inline-end-width",
    @"border-inline-end-style",
    @"border-inline-end-color",
    @"border-inline-end",
    @"border-block-width",
    @"border-block-style",
    @"border-block-color",
    @"border-block",
    @"border-inline-width",
    @"border-inline-style",
    @"border-inline-color",
    @"border-inline",
    @"border-start-start-radius",
    @"border-start-end-radius",
    @"border-end-start-radius",
    @"border-end-end-radius",
    @"text-decoration-line",
    @"text-decoration-style",
    @"text-decoration-color",
    @"text-decoration-thickness",
    @"text-underline-offset",
    @"text-underline-position",
    @"text-decoration-skip-ink",
    @"outline-color",
    @"outline-style",
    @"outline-width",
    @"outline-offset",
    color,
    @"background-color",
    @"background-image",
    @"background-repeat",
    @"background-attachment",
    @"background-position",
    @"background-clip",
    @"background-origin",
    @"background-size",
    background,
    @"mask-image",
    @"-webkit-mask-image",
    @"mask-mode",
    @"mask-repeat",
    @"-webkit-mask-repeat",
    @"mask-position",
    @"-webkit-mask-position",
    @"-webkit-mask-position-x",
    @"-webkit-mask-position-y",
    @"mask-clip",
    @"-webkit-mask-clip",
    @"mask-origin",
    @"-webkit-mask-origin",
    @"mask-size",
    @"-webkit-mask-size",
    @"mask-composite",
    @"-webkit-mask-composite",
    mask,
    @"-webkit-mask",
    @"flex-direction",
    @"justify-content",
    @"align-items",
    @"align-self",
    @"justify-items",
    @"justify-self",
    @"place-items",
    @"place-self",
    @"align-content",
    @"place-content",
    order,
    gap,
    @"flex-grow",
    @"flex-shrink",
    @"flex-basis",
    flex,
    @"flex-wrap",
    @"flex-flow",
    font,
    @"font-family",
    @"animation-name",
    @"animation-duration",
    @"animation-timing-function",
    @"animation-delay",
    @"animation-iteration-count",
    @"animation-direction",
    @"animation-fill-mode",
    @"animation-play-state",
    animation,
    @"transition-property",
    @"transition-duration",
    @"transition-timing-function",
    @"transition-delay",
    @"transition-behavior",
    transition,
    @"font-size",
    @"font-weight",
    @"font-style",
    @"text-decoration",
    outline,
    @"text-transform",
    @"text-align",
    @"text-indent",
    @"vertical-align",
    @"table-layout",
    visibility,
    cursor,
    @"user-select",
    @"-webkit-user-select",
    @"pointer-events",
    fill,
    @"fill-rule",
    @"fill-opacity",
    stroke,
    @"stroke-width",
    @"stroke-opacity",
    @"stroke-linecap",
    @"stroke-linejoin",
    @"stroke-miterlimit",
    @"stroke-dasharray",
    @"stroke-dashoffset",
    @"font-feature-settings",
    @"font-optical-sizing",
    @"font-kerning",
    @"font-variant-ligatures",
    @"font-variant-position",
    @"font-variant-caps",
    @"font-variant-numeric",
    @"font-variant-alternates",
    @"font-variant-east-asian",
    @"font-variant",
    @"font-synthesis-small-caps",
    @"font-variation-settings",
    @"white-space",
    @"white-space-collapse",
    @"text-wrap-mode",
    @"text-wrap-style",
    @"text-wrap",
    @"overflow-wrap",
    @"word-wrap",
    @"list-style-type",
    quotes,
    @"list-style",
    border,
    @"border-top",
    @"border-right",
    @"border-bottom",
    @"border-left",
    @"border-spacing",
    @"border-collapse",
    @"caption-side",
    direction,
    @"line-height",
    @"letter-spacing",
    @"word-spacing",
    @"grid-template-columns",
    @"grid-template-rows",
    @"grid-template-areas",
    @"grid-template",
    @"grid",
    @"grid-area",
    @"grid-row-start",
    @"grid-column-start",
    @"grid-row-end",
    @"grid-column-end",
    @"grid-row",
    @"grid-column",
    @"grid-auto-flow",
    @"grid-auto-rows",
    @"grid-auto-columns",
    @"column-gap",
    @"row-gap",
    // CSS Box Alignment 3 §8.4: legacy name aliases of `gap`, `row-gap`, `column-gap`.
    @"grid-gap",
    @"grid-row-gap",
    @"grid-column-gap",
    // CSS Multi-column 1 and CSS Fragmentation 3 (with the legacy aliases of §3.1).
    @"column-width",
    @"column-count",
    columns,
    @"column-fill",
    @"column-span",
    @"column-rule-color",
    @"column-rule-style",
    @"column-rule-width",
    @"column-rule",
    @"break-before",
    @"break-after",
    @"break-inside",
    @"page-break-before",
    @"page-break-after",
    @"page-break-inside",
    @"-webkit-column-break-before",
    @"-webkit-column-break-after",
    @"-webkit-column-break-inside",
    orphans,
    widows,
    content,

    pub fn affectedFields(comptime property: Property) []const struct { groups.Tag, []const @Type(.enum_literal) } {
        // zig fmt: off
        return comptime switch (property) {
            .all                      => unreachable,

            .display                  => &.{.{.box_style       , &.{.display}       }},
            .position                 => &.{.{.box_style       , &.{.position}      }},
            .float                    => &.{.{.box_style       , &.{.float}         }},
            .clear                    => &.{.{.box_style       , &.{.clear}         }},
            .@"z-index"               => &.{.{.z_index         , &.{.z_index}       }},
            .overflow                 => &.{.{.box_style       , &.{.overflow_x, .overflow_y}}},
            .@"overflow-x"            => &.{.{.box_style       , &.{.overflow_x}    }},
            .@"overflow-y"            => &.{.{.box_style       , &.{.overflow_y}    }},
            .@"flex-direction"         => &.{.{.box_style       , &.{.flex_direction} }},
            .@"justify-content"        => &.{.{.box_style       , &.{.justify_content}}},
            .@"align-items"            => &.{.{.box_style       , &.{.align_items}   }},
            .@"align-self"             => &.{.{.box_style       , &.{.align_self}    }},
            .@"justify-items"          => &.{.{.box_style       , &.{.justify_items} }},
            .@"justify-self"           => &.{.{.box_style       , &.{.justify_self}  }},
            .@"place-items"            => &.{.{.box_style       , &.{.align_items, .justify_items} }},
            .@"place-self"             => &.{.{.box_style       , &.{.align_self, .justify_self} }},
            .@"align-content"          => &.{.{.box_style       , &.{.align_content, .align_content_overflow} }},
            .@"place-content"          => &.{.{.box_style       , &.{.align_content, .align_content_overflow, .justify_content} }},
            .order                     => &.{.{.box_style       , &.{.order}         }},
            .gap, .@"grid-gap"         => &.{.{.box_style       , &.{.column_gap, .row_gap} }},
            .@"flex-grow"              => &.{.{.box_style       , &.{.flex_grow}     }},
            .@"flex-shrink"            => &.{.{.box_style       , &.{.flex_shrink}   }},
            .@"flex-basis"             => &.{.{.box_style       , &.{.flex_basis}    }},
            .flex                      => &.{.{.box_style       , &.{.flex_grow, .flex_shrink, .flex_basis} }},
            .@"flex-wrap"              => &.{.{.box_style       , &.{.flex_wrap}     }},
            .@"flex-flow"               => &.{.{.box_style       , &.{.flex_direction, .flex_wrap} }},
            .opacity                  => &.{.{.opacity         , &.{.opacity}       }},
            .@"box-shadow"             => &.{.{.box_shadow      , &.{.box_shadow}    }},
            .@"text-shadow"            => &.{.{.text_shadow     , &.{.text_shadow}   }},
            .fill                       => &.{.{.svg_paint       , &.{.fill} }},
            .@"fill-rule"               => &.{.{.svg_paint       , &.{.fill_rule} }},
            .@"fill-opacity"            => &.{.{.svg_paint       , &.{.fill_opacity} }},
            .stroke                     => &.{.{.svg_paint       , &.{.stroke} }},
            .@"stroke-width"            => &.{.{.svg_paint       , &.{.stroke_width} }},
            .@"stroke-opacity"          => &.{.{.svg_paint       , &.{.stroke_opacity} }},
            .@"stroke-linecap"          => &.{.{.svg_paint       , &.{.stroke_linecap} }},
            .@"stroke-linejoin"         => &.{.{.svg_paint       , &.{.stroke_linejoin} }},
            .@"stroke-miterlimit"       => &.{.{.svg_paint       , &.{.stroke_miterlimit} }},
            .@"stroke-dasharray"        => &.{.{.svg_paint       , &.{.stroke_dasharray} }},
            .@"stroke-dashoffset"       => &.{.{.svg_paint       , &.{.stroke_dashoffset} }},
            .@"counter-reset"          => &.{.{.counters        , &.{.counter_reset}     }},
            .@"counter-increment"      => &.{.{.counters        , &.{.counter_increment} }},
            .@"counter-set"            => &.{.{.counters        , &.{.counter_set}       }},
            .@"list-style-position"    => &.{.{.font            , &.{.list_style_position}}},
            .@"list-style-image"       => &.{.{.font            , &.{.list_style_image}  }},
            .transform                => &.{.{.transform       , &.{.transform}     }},
            .translate                => &.{.{.transform       , &.{.translate}     }},
            .rotate                   => &.{.{.transform       , &.{.rotate}        }},
            .scale                    => &.{.{.transform       , &.{.scale}         }},
            .@"transform-origin"      => &.{.{.transform       , &.{.origin}        }},
            .@"transform-box"         => &.{.{.transform       , &.{.box}           }},
            .@"object-fit"             => &.{.{.object          , &.{.fit}           }},
            .@"object-position"        => &.{.{.object          , &.{.position_x, .position_y}}},
            .@"clip-path", .@"-webkit-clip-path" => &.{.{.clip_path, &.{.clip_path}}},
            .@"box-sizing"             => &.{.{.content_width   , &.{.box_sizing}    }},
            .@"aspect-ratio"           => &.{.{.content_width   , &.{.aspect_ratio}  }},
            .@"container-type"         => &.{.{.box_style       , &.{.container_type}}},
            .@"container-name"         => &.{.{.box_style       , &.{.container_name}}},
            .@"content-visibility"     => &.{.{.box_style       , &.{.content_visibility}}},
            .isolation                 => &.{.{.box_style       , &.{.isolation}}},
            .@"text-overflow"          => &.{.{.box_style       , &.{.text_overflow}}},
            .@"stop-color"             => &.{.{.svg_stop        , &.{.stop_color}}},
            .@"stop-opacity"           => &.{.{.svg_stop        , &.{.stop_opacity}}},
            .@"will-change"            => &.{.{.box_style       , &.{.will_change}}},
            .@"mix-blend-mode"         => &.{.{.box_style       , &.{.mix_blend_mode}}},
            .filter                    => &.{.{.filter          , &.{.filter}}},
            .@"scrollbar-gutter"       => &.{.{.box_style       , &.{.scrollbar_gutter}}},
            .@"scrollbar-width"        => &.{.{.box_style       , &.{.scrollbar_width}}},
            .appearance, .@"-webkit-appearance" => &.{.{.box_style, &.{.appearance}}},
            .@"-webkit-box-orient"     => &.{.{.box_style       , &.{.box_orient}}},
            .@"-webkit-box-direction"  => &.{.{.box_style       , &.{.box_direction}}},
            .@"-webkit-box-pack"       => &.{.{.box_style       , &.{.box_pack}}},
            .@"-webkit-box-align"      => &.{.{.box_style       , &.{.box_align}}},
            .@"-webkit-box-flex"       => &.{.{.box_style       , &.{.box_flex}}},
            .@"-webkit-box-ordinal-group" => &.{.{.box_style    , &.{.box_ordinal_group}}},
            .@"-webkit-line-clamp"     => &.{.{.box_style       , &.{.line_clamp}}},
            .contain                   => &.{.{.box_style       , &.{.contain}}},
            .@"contain-intrinsic-width"       => &.{.{.box_style, &.{.contain_intrinsic_width}}},
            .@"contain-intrinsic-height"      => &.{.{.box_style, &.{.contain_intrinsic_height}}},
            .@"contain-intrinsic-inline-size" => &.{.{.box_style, &.{.contain_intrinsic_width}}},
            .@"contain-intrinsic-block-size"  => &.{.{.box_style, &.{.contain_intrinsic_height}}},
            .@"contain-intrinsic-size"        => &.{.{.box_style, &.{ .contain_intrinsic_width, .contain_intrinsic_height }}},
            .container                 => &.{.{.box_style       , &.{.container_name, .container_type}}},
            .width                    => &.{.{.content_width   , &.{.width}         }},
            .@"min-width"             => &.{.{.content_width   , &.{.min_width}     }},
            .@"max-width"             => &.{.{.content_width   , &.{.max_width}     }},
            .height                   => &.{.{.content_height  , &.{.height}        }},
            .@"min-height"            => &.{.{.content_height  , &.{.min_height}    }},
            .@"max-height"            => &.{.{.content_height  , &.{.max_height}    }},
            .@"padding-left"          => &.{.{.horizontal_edges, &.{.padding_left}  }},
            .@"padding-right"         => &.{.{.horizontal_edges, &.{.padding_right} }},
            .@"padding-top"           => &.{.{.vertical_edges  , &.{.padding_top}   }},
            .@"padding-bottom"        => &.{.{.vertical_edges  , &.{.padding_bottom}}},
            .padding                  => &.{
                .{.horizontal_edges, &.{.padding_left, .padding_right}},
                .{.vertical_edges,   &.{.padding_top, .padding_bottom}},
            },
            .@"inline-size"           => &.{.{.content_width   , &.{.width}         }},
            .@"min-inline-size"       => &.{.{.content_width   , &.{.min_width}     }},
            .@"max-inline-size"       => &.{.{.content_width   , &.{.max_width}     }},
            .@"block-size"            => &.{.{.content_height  , &.{.height}        }},
            .@"min-block-size"        => &.{.{.content_height  , &.{.min_height}    }},
            .@"max-block-size"        => &.{.{.content_height  , &.{.max_height}    }},
            // Logical aliases — LTR maps inline-start→left, inline-end→right.
            .@"padding-inline-start"  => &.{.{.horizontal_edges, &.{.padding_left}  }},
            .@"padding-inline-end"    => &.{.{.horizontal_edges, &.{.padding_right} }},
            .@"padding-block-start"   => &.{.{.vertical_edges  , &.{.padding_top}   }},
            .@"padding-block-end"     => &.{.{.vertical_edges  , &.{.padding_bottom}}},
            // CSS Logical 1 §4.4: the two-value shorthands of an axis.
            .@"padding-inline"        => &.{.{.horizontal_edges, &.{.padding_left, .padding_right}}},
            .@"padding-block"         => &.{.{.vertical_edges  , &.{.padding_top, .padding_bottom}}},
            .@"border-left-width"     => &.{.{.horizontal_edges, &.{.border_left}   }},
            .@"border-right-width"    => &.{.{.horizontal_edges, &.{.border_right}  }},
            .@"border-top-width"      => &.{.{.vertical_edges  , &.{.border_top}    }},
            .@"border-bottom-width"   => &.{.{.vertical_edges  , &.{.border_bottom} }},
            .@"border-width"          => &.{
                .{.horizontal_edges, &.{.border_left, .border_right}},
                .{.vertical_edges,   &.{.border_top, .border_bottom}},
            },
            .@"margin-left"           => &.{.{.horizontal_edges, &.{.margin_left}   }},
            .@"margin-right"          => &.{.{.horizontal_edges, &.{.margin_right}  }},
            .@"margin-top"            => &.{.{.vertical_edges  , &.{.margin_top}    }},
            .@"margin-bottom"         => &.{.{.vertical_edges  , &.{.margin_bottom} }},
            .margin                   => &.{
                .{.horizontal_edges, &.{.margin_left, .margin_right}},
                .{.vertical_edges,   &.{.margin_top, .margin_bottom}},
            },
            // Logical aliases (LTR mapping).
            .@"margin-inline-start"   => &.{.{.horizontal_edges, &.{.margin_left}   }},
            .@"margin-inline-end"     => &.{.{.horizontal_edges, &.{.margin_right}  }},
            .@"margin-block-start"    => &.{.{.vertical_edges  , &.{.margin_top}    }},
            .@"margin-block-end"      => &.{.{.vertical_edges  , &.{.margin_bottom} }},
            .@"margin-inline"         => &.{.{.horizontal_edges, &.{.margin_left, .margin_right}}},
            .@"margin-block"          => &.{.{.vertical_edges  , &.{.margin_top, .margin_bottom}}},
            .left                     => &.{.{.insets          , &.{.left}          }},
            .right                    => &.{.{.insets          , &.{.right}         }},
            .top                      => &.{.{.insets          , &.{.top}           }},
            .bottom                   => &.{.{.insets          , &.{.bottom}        }},
            // CSS Logical 1 §4.3: `inset` sets the four physical inset properties.
            .inset                    => &.{.{.insets          , &.{.top, .right, .bottom, .left}}},
            // Logical insets (LTR, horizontal writing mode mapping).
            .@"inset-inline-start"    => &.{.{.insets          , &.{.left}          }},
            .@"inset-inline-end"      => &.{.{.insets          , &.{.right}         }},
            .@"inset-block-start"     => &.{.{.insets          , &.{.top}           }},
            .@"inset-block-end"       => &.{.{.insets          , &.{.bottom}        }},
            .@"inset-inline"          => &.{.{.insets          , &.{.left, .right}  }},
            .@"inset-block"           => &.{.{.insets          , &.{.top, .bottom}  }},
            .@"border-left-color"     => &.{.{.border_colors   , &.{.left}          }},
            .@"border-right-color"    => &.{.{.border_colors   , &.{.right}         }},
            .@"border-top-color"      => &.{.{.border_colors   , &.{.top}           }},
            .@"border-bottom-color"   => &.{.{.border_colors   , &.{.bottom}        }},
            .@"border-color"          => &.{
                .{.border_colors, &.{.top, .right, .bottom, .left}},
            },
            .@"border-left-style"     => &.{.{.border_styles   , &.{.left}          }},
            .@"border-right-style"    => &.{.{.border_styles   , &.{.right}         }},
            .@"border-top-style"      => &.{.{.border_styles   , &.{.top}           }},
            .@"border-bottom-style"   => &.{.{.border_styles   , &.{.bottom}        }},
            .@"border-style"          => &.{
                .{.border_styles, &.{.top, .right, .bottom, .left}},
            },
            .@"border-radius"         => &.{.{.border_radii, &.{.top_left, .top_right, .bottom_right, .bottom_left}}},
            .@"border-top-left-radius"     => &.{.{.border_radii, &.{.top_left}}},
            .@"border-top-right-radius"    => &.{.{.border_radii, &.{.top_right}}},
            .@"border-bottom-right-radius" => &.{.{.border_radii, &.{.bottom_right}}},
            .@"border-bottom-left-radius"  => &.{.{.border_radii, &.{.bottom_left}}},
            .@"border-block-start-width" => &.{.{.vertical_edges, &.{.border_top}}},
            .@"border-block-start-style" => &.{.{.border_styles, &.{.top}}},
            .@"border-block-start-color" => &.{.{.border_colors, &.{.top}}},
            .@"border-block-start" => &.{
                .{.vertical_edges, &.{.border_top}},
                .{.border_colors, &.{.top}},
                .{.border_styles, &.{.top}},
            },
            .@"border-block-end-width" => &.{.{.vertical_edges, &.{.border_bottom}}},
            .@"border-block-end-style" => &.{.{.border_styles, &.{.bottom}}},
            .@"border-block-end-color" => &.{.{.border_colors, &.{.bottom}}},
            .@"border-block-end" => &.{
                .{.vertical_edges, &.{.border_bottom}},
                .{.border_colors, &.{.bottom}},
                .{.border_styles, &.{.bottom}},
            },
            .@"border-inline-start-width" => &.{.{.horizontal_edges, &.{.border_left}}},
            .@"border-inline-start-style" => &.{.{.border_styles, &.{.left}}},
            .@"border-inline-start-color" => &.{.{.border_colors, &.{.left}}},
            .@"border-inline-start" => &.{
                .{.horizontal_edges, &.{.border_left}},
                .{.border_colors, &.{.left}},
                .{.border_styles, &.{.left}},
            },
            .@"border-inline-end-width" => &.{.{.horizontal_edges, &.{.border_right}}},
            .@"border-inline-end-style" => &.{.{.border_styles, &.{.right}}},
            .@"border-inline-end-color" => &.{.{.border_colors, &.{.right}}},
            .@"border-inline-end" => &.{
                .{.horizontal_edges, &.{.border_right}},
                .{.border_colors, &.{.right}},
                .{.border_styles, &.{.right}},
            },
            .@"border-block-width" => &.{.{.vertical_edges, &.{.border_top, .border_bottom}}},
            .@"border-block-style" => &.{.{.border_styles, &.{.top, .bottom}}},
            .@"border-block-color" => &.{.{.border_colors, &.{.top, .bottom}}},
            .@"border-block" => &.{
                .{.vertical_edges, &.{.border_top, .border_bottom}},
                .{.border_colors, &.{.top, .bottom}},
                .{.border_styles, &.{.top, .bottom}},
            },
            .@"border-inline-width" => &.{.{.horizontal_edges, &.{.border_left, .border_right}}},
            .@"border-inline-style" => &.{.{.border_styles, &.{.left, .right}}},
            .@"border-inline-color" => &.{.{.border_colors, &.{.left, .right}}},
            .@"border-inline" => &.{
                .{.horizontal_edges, &.{.border_left, .border_right}},
                .{.border_colors, &.{.left, .right}},
                .{.border_styles, &.{.left, .right}},
            },
            .@"border-start-start-radius" => &.{.{.border_radii, &.{.top_left}}},
            .@"border-start-end-radius" => &.{.{.border_radii, &.{.top_right}}},
            .@"border-end-start-radius" => &.{.{.border_radii, &.{.bottom_left}}},
            .@"border-end-end-radius" => &.{.{.border_radii, &.{.bottom_right}}},
            .@"text-decoration-line"  => &.{.{.text_decoration, &.{.line}}},
            .@"text-decoration-style" => &.{.{.text_decoration, &.{.style}}},
            .@"text-decoration-color" => &.{.{.text_decoration, &.{.color}}},
            .@"text-decoration-thickness" => &.{.{.text_decoration, &.{.thickness}}},
            .@"text-underline-offset" => &.{.{.font           , &.{.text_underline_offset}}},
            .@"text-underline-position" => &.{.{.font         , &.{.text_underline_position}}},
            .@"outline-color"         => &.{.{.outline, &.{.color}}},
            .@"outline-style"         => &.{.{.outline, &.{.style}}},
            .@"outline-width"         => &.{.{.outline, &.{.width}}},
            .@"outline-offset"        => &.{.{.outline, &.{.offset}}},
            .@"text-decoration-skip-ink" => &.{.{.font        , &.{.text_decoration_skip_ink}}},
            .color                    => &.{.{.color           , &.{.color}         }},
            .@"background-color"      => &.{.{.background_color, &.{.color}         }},
            .@"background-image"      => &.{.{.background      , &.{.image}         }},
            .@"background-repeat"     => &.{.{.background      , &.{.repeat}        }},
            .@"background-attachment" => &.{.{.background      , &.{.attachment}    }},
            .@"background-position"   => &.{.{.background      , &.{.position}      }},
            .@"background-clip"       => &.{.{.background_clip , &.{.clip}          }},
            .@"background-origin"     => &.{.{.background      , &.{.origin}        }},
            .@"background-size"       => &.{.{.background      , &.{.size}          }},
            .background               => &.{
                .{.background_color, &.{.color}},
                .{.background,       &.{.image, .repeat, .attachment, .position, .origin, .size}},
                .{.background_clip,  &.{.clip}},
            },
            .@"mask-image" => &.{.{.mask, &.{.image}}},
            .@"-webkit-mask-image" => &.{.{.mask, &.{.image}}},
            .@"mask-mode" => &.{.{.mask, &.{.mode}}},
            .@"mask-repeat" => &.{.{.mask, &.{.repeat}}},
            .@"-webkit-mask-repeat" => &.{.{.mask, &.{.repeat}}},
            .@"mask-position" => &.{.{.mask, &.{.position_x, .position_y}}},
            .@"-webkit-mask-position" => &.{.{.mask, &.{.position_x, .position_y}}},
            .@"-webkit-mask-position-x" => &.{.{.mask, &.{.position_x}}},
            .@"-webkit-mask-position-y" => &.{.{.mask, &.{.position_y}}},
            .@"mask-clip" => &.{.{.mask, &.{.clip}}},
            .@"-webkit-mask-clip" => &.{.{.mask, &.{.clip}}},
            .@"mask-origin" => &.{.{.mask, &.{.origin}}},
            .@"-webkit-mask-origin" => &.{.{.mask, &.{.origin}}},
            .@"mask-size" => &.{.{.mask, &.{.size}}},
            .@"-webkit-mask-size" => &.{.{.mask, &.{.size}}},
            .@"mask-composite" => &.{.{.mask, &.{.composite}}},
            .@"-webkit-mask-composite" => &.{.{.mask, &.{.composite}}},
            .mask => &.{.{.mask, &.{.image, .mode, .repeat, .position_x, .position_y, .clip, .origin, .size, .composite}}},
            .@"-webkit-mask" => &.{.{.mask, &.{.image, .mode, .repeat, .position_x, .position_y, .clip, .origin, .size, .composite}}},
            .font                     => &.{.{.font           , &.{.font_family, .font_family_list, .font_chain, .generic_monospace, .font_size, .font_size_info, .font_weight, .font_style, .line_height, .font_feature_settings, .font_optical_sizing, .font_variation_settings, .font_kerning, .font_variant_ligatures, .font_variant_position, .font_variant_caps, .font_variant_numeric, .font_variant_alternates, .font_variant_east_asian}}},
            .@"font-family"            => &.{.{.font           , &.{.font_family, .font_family_list, .font_chain, .generic_monospace}}},
            .@"font-size"             => &.{.{.font           , &.{.font_size, .font_size_info}}},
            .@"font-weight"           => &.{.{.font           , &.{.font_weight}   }},
            .@"font-style"            => &.{.{.font           , &.{.font_style}    }},
            .@"text-transform"         => &.{.{.font           , &.{.text_transform}}},
            .@"text-decoration"       => &.{.{.text_decoration, &.{.line, .style, .color, .thickness}}},
            .outline                  => &.{.{.outline, &.{.color, .style, .width}}},
            .@"text-align"            => &.{.{.font           , &.{.text_align}    }},
            .@"text-indent"           => &.{.{.font           , &.{.text_indent}   }},
            .@"vertical-align"        => &.{.{.box_style      , &.{.vertical_align}}},
            .@"table-layout"          => &.{.{.box_style      , &.{.table_layout}}},
            .visibility               => &.{.{.font           , &.{.visibility}    }},
            .cursor                   => &.{.{.font           , &.{.cursor}        }},
            .@"user-select"           => &.{.{.font           , &.{.user_select}   }},
            .@"-webkit-user-select"   => &.{.{.font           , &.{.user_select}   }},
            .@"pointer-events"        => &.{.{.font           , &.{.pointer_events}}},
.@"white-space"            => &.{.{.font           , &.{ .white_space_collapse, .text_wrap_mode }}},
.@"white-space-collapse"   => &.{.{.font           , &.{.white_space_collapse}}},
.@"text-wrap-mode"         => &.{.{.font           , &.{.text_wrap_mode}}},
.@"text-wrap-style"        => &.{.{.font           , &.{.text_wrap_style}}},
.@"text-wrap"              => &.{.{.font           , &.{ .text_wrap_mode, .text_wrap_style }}},
.@"overflow-wrap"          => &.{.{.font           , &.{.overflow_wrap} }},
.@"word-wrap"              => &.{.{.font           , &.{.overflow_wrap} }},
            .@"list-style-type"        => &.{.{.font           , &.{.list_style_type}}},
            .quotes                    => &.{.{.font           , &.{.quotes}}},
            .@"animation-name"            => &.{.{.animation, &.{.name}}},
            .@"animation-duration"        => &.{.{.animation, &.{.duration}}},
            .@"animation-timing-function" => &.{.{.animation, &.{.timing_function}}},
            .@"animation-delay"           => &.{.{.animation, &.{.delay}}},
            .@"animation-iteration-count" => &.{.{.animation, &.{.iteration_count}}},
            .@"animation-direction"       => &.{.{.animation, &.{.direction}}},
            .@"animation-fill-mode"       => &.{.{.animation, &.{.fill_mode}}},
            .@"animation-play-state"      => &.{.{.animation, &.{.play_state}}},
            .animation                    => &.{.{.animation, &.{.name, .duration, .timing_function, .delay, .iteration_count, .direction, .fill_mode, .play_state}}},
            .@"transition-property"        => &.{.{.transition, &.{.property}}},
            .@"transition-duration"        => &.{.{.transition, &.{.duration}}},
            .@"transition-timing-function" => &.{.{.transition, &.{.timing_function}}},
            .@"transition-delay"           => &.{.{.transition, &.{.delay}}},
            .@"transition-behavior"        => &.{.{.transition, &.{.behavior}}},
            .transition                   => &.{.{.transition, &.{.property, .duration, .timing_function, .delay, .behavior}}},
            .@"list-style"             => &.{.{.font           , &.{.list_style_type, .list_style_position, .list_style_image}}},
            .border                   => &.{
                .{.horizontal_edges, &.{.border_left, .border_right}},
                .{.vertical_edges,   &.{.border_top, .border_bottom}},
                .{.border_colors, &.{.top, .right, .bottom, .left}},
                .{.border_styles, &.{.top, .right, .bottom, .left}},
            },
            .@"border-top"            => &.{
                .{.vertical_edges, &.{.border_top}},
                .{.border_colors, &.{.top}},
                .{.border_styles, &.{.top}},
            },
            .@"border-right"          => &.{
                .{.horizontal_edges, &.{.border_right}},
                .{.border_colors, &.{.right}},
                .{.border_styles, &.{.right}},
            },
            .@"border-bottom"         => &.{
                .{.vertical_edges, &.{.border_bottom}},
                .{.border_colors, &.{.bottom}},
                .{.border_styles, &.{.bottom}},
            },
            .@"border-left"           => &.{
                .{.horizontal_edges, &.{.border_left}},
                .{.border_colors, &.{.left}},
                .{.border_styles, &.{.left}},
            },
            .@"border-spacing"        => &.{.{.font           , &.{.border_spacing}}},
            .@"border-collapse"       => &.{.{.font           , &.{.border_collapse}}},
            .@"caption-side"          => &.{.{.font           , &.{.caption_side}}},
            .direction                => &.{.{.font           , &.{.direction}}},
            .@"line-height"           => &.{.{.font           , &.{.line_height}   }},
            .@"font-feature-settings" => &.{.{.font           , &.{.font_feature_settings}}},
            .@"font-optical-sizing"   => &.{.{.font           , &.{.font_optical_sizing}}},
            .@"font-kerning"          => &.{.{.font           , &.{.font_kerning}}},
            .@"font-variant-ligatures" => &.{.{.font          , &.{.font_variant_ligatures}}},
            .@"font-variant-position" => &.{.{.font           , &.{.font_variant_position}}},
            .@"font-variant-caps"     => &.{.{.font           , &.{.font_variant_caps}}},
            .@"font-variant-numeric"  => &.{.{.font           , &.{.font_variant_numeric}}},
            .@"font-variant-alternates" => &.{.{.font         , &.{.font_variant_alternates}}},
            .@"font-variant-east-asian" => &.{.{.font         , &.{.font_variant_east_asian}}},
            .@"font-variant"          => &.{.{.font           , &.{.font_variant_ligatures, .font_variant_position, .font_variant_caps, .font_variant_numeric, .font_variant_alternates, .font_variant_east_asian}}},
            .@"font-synthesis-small-caps" => &.{.{.font       , &.{.font_synthesis_small_caps}}},
            .@"font-variation-settings" => &.{.{.font         , &.{.font_variation_settings}}},
            .@"letter-spacing"        => &.{.{.font           , &.{.letter_spacing}}},
            .@"word-spacing"          => &.{.{.font           , &.{.word_spacing}  }},
            .@"grid-template-columns"  => &.{.{.grid_template   , &.{.columns}       }},
            .@"grid-template-rows"     => &.{.{.grid_template   , &.{.rows}          }},
            .@"grid-template-areas"    => &.{.{.grid_template   , &.{.areas}         }},
            .@"grid-template"          => &.{.{.grid_template   , &.{.columns, .rows, .areas} }},
            .@"grid"                   => &.{.{.grid_template   , &.{.columns, .rows, .areas, .auto_flow, .auto_columns, .auto_rows} }},
            .@"grid-area"              => &.{.{.box_style       , &.{.grid_row_start, .grid_column_start, .grid_row_end, .grid_column_end}}},
            .@"grid-row-start"         => &.{.{.box_style       , &.{.grid_row_start}}},
            .@"grid-column-start"      => &.{.{.box_style       , &.{.grid_column_start}}},
            .@"grid-row-end"           => &.{.{.box_style       , &.{.grid_row_end}}},
            .@"grid-column-end"        => &.{.{.box_style       , &.{.grid_column_end}}},
            .@"grid-row"               => &.{.{.box_style       , &.{.grid_row_start, .grid_row_end}}},
            .@"grid-column"            => &.{.{.box_style       , &.{.grid_column_start, .grid_column_end}}},
            .@"grid-auto-flow"         => &.{.{.grid_template   , &.{.auto_flow}     }},
            .@"grid-auto-rows"         => &.{.{.grid_template   , &.{.auto_rows}     }},
            .@"grid-auto-columns"      => &.{.{.grid_template   , &.{.auto_columns}  }},
            .@"column-gap", .@"grid-column-gap" => &.{.{.box_style, &.{.column_gap}    }},
            .@"row-gap", .@"grid-row-gap" => &.{.{.box_style    , &.{.row_gap}       }},
            .@"column-width"          => &.{.{.multicol, &.{.column_width}}},
            .@"column-count"          => &.{.{.multicol, &.{.column_count}}},
            .columns                  => &.{.{.multicol, &.{.column_width, .column_count}}},
            .@"column-fill"           => &.{.{.multicol, &.{.column_fill}}},
            .@"column-span"           => &.{.{.multicol, &.{.column_span}}},
            .@"column-rule-color"     => &.{.{.multicol, &.{.rule_color}}},
            .@"column-rule-style"     => &.{.{.multicol, &.{.rule_style}}},
            .@"column-rule-width"     => &.{.{.multicol, &.{.rule_width}}},
            .@"column-rule"           => &.{.{.multicol, &.{.rule_width, .rule_style, .rule_color}}},
            .@"break-before", .@"page-break-before", .@"-webkit-column-break-before" => &.{.{.multicol, &.{.break_before}}},
            .@"break-after", .@"page-break-after", .@"-webkit-column-break-after" => &.{.{.multicol, &.{.break_after}}},
            .@"break-inside", .@"page-break-inside", .@"-webkit-column-break-inside" => &.{.{.multicol, &.{.break_inside}}},
            .orphans                  => &.{.{.font, &.{.orphans}}},
            .widows                   => &.{.{.font, &.{.widows}}},
            .content                   => &.{.{.generated_content, &.{.content}      }},
        };
        // zig fmt: on
    }

    pub fn ParseFnReturnType(comptime property: Property) type {
        const ns = struct {
            fn GroupFieldsStruct(comptime group: groups.Tag, field_tags: []const @Type(.enum_literal)) type {
                var fields: [field_tags.len]std.builtin.Type.StructField = undefined;
                for (&fields, field_tags) |*field, tag| {
                    const FieldType = group.FieldType(tag);
                    const Type = switch (group.size()) {
                        .single => groups.SingleValue(FieldType),
                        .multi => groups.MultiValue(FieldType),
                    };
                    const default: Type = .undeclared;
                    field.* = .{
                        .name = @tagName(tag),
                        .type = Type,
                        .alignment = @alignOf(Type),
                        .is_comptime = false,
                        .default_value_ptr = &default,
                    };
                }
                return @Type(.{ .@"struct" = .{
                    .layout = .auto,
                    .fields = &fields,
                    .decls = &.{},
                    .is_tuple = false,
                } });
            }
        };

        const affected_fields = property.affectedFields();
        var fields: [affected_fields.len]std.builtin.Type.StructField = undefined;
        for (&fields, affected_fields) |*field, group| {
            const Type = ns.GroupFieldsStruct(group[0], group[1]);
            field.* = .{
                .name = @tagName(group[0]),
                .type = Type,
                .alignment = @alignOf(Type),
                .is_comptime = false,
                .default_value_ptr = &Type{},
            };
        }
        return @Type(.{ .@"struct" = .{
            .layout = .auto,
            .fields = &fields,
            .decls = &.{},
            .is_tuple = false,
        } });
    }

    fn declaredValueFromCwk(comptime property: Property, cwk: zss.values.types.CssWideKeyword) property.ParseFnReturnType() {
        var result: property.ParseFnReturnType() = undefined;
        inline for (@typeInfo(property.ParseFnReturnType()).@"struct".fields) |group_field| {
            inline for (@typeInfo(group_field.type).@"struct".fields) |value_field| {
                @field(@field(result, group_field.name), value_field.name) = switch (cwk) {
                    .initial => .initial,
                    .inherit => .inherit,
                    .unset => .unset,
                };
            }
        }
        return result;
    }
};

// TODO: Pick a "smarter" number
// TODO: Consider just creating a buffer ourselves instead of requiring the user to provide one
// The `background` shorthand holds seven lists of up to `max_list_len` values.
pub const recommended_buffer_size = Declarations.max_list_len * 128;

pub fn parseDeclarationsFromAst(
    env: *Environment,
    ast: Ast,
    source_code: SourceCode,
    /// A byte buffer that will be used for temporary dynamic allocations.
    /// See also: `recommended_buffer_size`.
    buffer: []u8,
    /// The last declaration in a list of declarations, or 0 if the list is empty.
    last_declaration_index: Ast.Index,
    urls: Urls.Managed,
) !Declarations.Block {
    var ctx = ValueContext.init(ast, source_code);
    if (env.viewport_width_px > 0) ctx.viewport_width_px = @floatFromInt(env.viewport_width_px);
    if (env.viewport_height_px > 0) ctx.viewport_height_px = @floatFromInt(env.viewport_height_px);
    ctx.env = env;
    var fba = std.heap.FixedBufferAllocator.init(buffer);
    const block = try env.decls.openBlock(env.allocator);

    // We parse declarations in the reverse order in which they appear.
    // This is because later declarations will override previous ones.
    var index = last_declaration_index;
    while (@intFromEnum(index) != 0) {
        const importance: Importance = switch (index.tag(ast)) {
            .declaration_important => .important,
            .declaration_normal => .normal,
            else => unreachable,
        };
        try parseDeclaration(env, &ctx, &fba, urls, index, importance);
        index = index.extra(ast).index;
    }

    env.decls.closeBlock();
    return block;
}

/// Whether the one declaration at `declaration_index` gives its property a value: it
/// is parsed into a declaration block of its own in `env` (`ctx.env` is `env`). CSSOM
/// §6.6 "parse a CSS declaration block" keeps only such declarations; `CSS.supports`
/// asks the same of one.
pub fn declarationParses(env: *Environment, ctx: *ValueContext, buffer: []u8, urls: Urls.Managed, declaration_index: Ast.Index) !bool {
    const importance: Importance = switch (declaration_index.tag(ctx.ast)) {
        .declaration_important => .important,
        .declaration_normal => .normal,
        else => return false,
    };
    var fba = std.heap.FixedBufferAllocator.init(buffer);
    const block = try env.decls.openBlock(env.allocator);
    try parseDeclaration(env, ctx, &fba, urls, declaration_index, importance);
    env.decls.closeBlock();
    return env.decls.hasValues(block, importance);
}

/// Whether the component sequence contains a var() function (at any depth).
fn containsVar(ctx: *ValueContext, sequence: Ast.Sequence) bool {
    var seq = sequence;
    while (seq.nextKeepSpaces(ctx.ast)) |index| {
        switch (index.tag(ctx.ast)) {
            .function => {
                if (ctx.source_code.identifierEqlIgnoreCase(index.location(ctx.ast), "var")) return true;
                if (containsVar(ctx, index.children(ctx.ast))) return true;
            },
            .simple_block_curly, .simple_block_square, .simple_block_paren => {
                if (containsVar(ctx, index.children(ctx.ast))) return true;
            },
            else => {},
        }
    }
    return false;
}

/// The source text of a declaration's value: from its first component to
/// the `;` or `}` ending the declaration (outside strings, comments and
/// nested blocks), without `!important` and surrounding white space.
pub fn declarationValueText(ctx: *ValueContext, declaration_index: Ast.Index) ?[]const u8 {
    var children = declaration_index.children(ctx.ast);
    const first = children.nextSkipSpaces(ctx.ast) orelse return null;
    const text = ctx.source_code.text;
    const start: usize = @intFromEnum(first.location(ctx.ast));
    var i = start;
    var depth: usize = 0;
    scan: while (i < text.len) : (i += 1) {
        switch (text[i]) {
            '"', '\'' => |quote| {
                i += 1;
                while (i < text.len and text[i] != quote) : (i += 1) {
                    if (text[i] == '\\') i += 1;
                }
            },
            '\\' => i += 1,
            '/' => if (i + 1 < text.len and text[i + 1] == '*') {
                const close = std.mem.indexOfPos(u8, text, i + 2, "*/") orelse break :scan;
                i = close + 1;
            },
            '(', '[', '{' => depth += 1,
            ')', ']' => depth -|= 1,
            '}' => {
                if (depth == 0) break :scan;
                depth -= 1;
            },
            ';' => if (depth == 0) break :scan,
            else => {},
        }
    }
    var value = std.mem.trim(u8, text[start..@min(i, text.len)], " \t\r\n\x0c");
    // `! important` ends the declaration (CSS Syntax 3 §5.4.6).
    if (value.len >= "important".len and std.ascii.eqlIgnoreCase(value[value.len - "important".len ..], "important")) {
        const before = std.mem.trimRight(u8, value[0 .. value.len - "important".len], " \t\r\n\x0c");
        if (before.len > 0 and before[before.len - 1] == '!') value = std.mem.trimRight(u8, before[0 .. before.len - 1], " \t\r\n\x0c");
    }
    if (value.len == 0) return null;
    return value;
}

fn parseCustomProperty(
    env: *Environment,
    ctx: *ValueContext,
    declaration_index: Ast.Index,
    importance: Importance,
) !void {
    // Extract property name (skip --)
    const name_location = declaration_index.location(ctx.ast);
    // Get the property name by iterating over identifier
    var name_buf: [256]u8 = undefined;
    var name_len: usize = 0;
    var name_it = ctx.source_code.identTokenIterator(name_location);
    // Skip first two characters (--)
    _ = name_it.next();
    _ = name_it.next();
    while (name_it.next()) |cp| {
        if (name_len >= name_buf.len) break;
        if (cp <= 0x7F) {
            name_buf[name_len] = @intCast(cp);
            name_len += 1;
        } else {
            // For non-ASCII, encode as UTF-8
            const encoded_len = std.unicode.utf8Encode(cp, name_buf[name_len..]) catch break;
            name_len += encoded_len;
        }
    }
    if (name_len == 0) return; // Invalid custom property
    
    // CSS Variables 1 §2: an empty value is valid (`--x:;` substitutes nothing).
    const value_slice = declarationValueText(ctx, declaration_index) orelse "";

    // Add to current declaration block
    try env.decls.addCustomProperty(
        env.allocator,
        importance,
        name_buf[0..name_len],
        value_slice,
    );
}


fn parseDeclaration(
    env: *Environment,
    ctx: *ValueContext,
    fba: *std.heap.FixedBufferAllocator,
    urls: Urls.Managed,
    declaration_index: Ast.Index,
    importance: Importance,
) !void {
    // TODO: If this property has already been declared, skip parsing a value entirely.
    const location = declaration_index.location(ctx.ast);
    
    // Check if it's a custom property (starts with --)
    const prop_start = @intFromEnum(location);
    if (prop_start + 2 <= ctx.source_code.text.len and
        ctx.source_code.text[prop_start] == '-' and
        ctx.source_code.text[prop_start + 1] == '-')
    {
        // Custom property - extract name and value
        try parseCustomProperty(env, ctx, declaration_index, importance);
        return;
    }
    
    const property = ctx.source_code.mapIdentifierEnum(location, Property) orelse {
        return;
    };
    // CSS Variables 1 §3: a value containing var() is parsed only after
    // substitution, per element; until then it claims the property's
    // fields with `unset` in the cascade (`zss.custom_properties`).
    if (property != .all and containsVar(ctx, declaration_index.children(ctx.ast))) {
        switch (property) {
            .all => unreachable,
            inline else => |comptime_property| {
                var mask: u32 = 0;
                var bit: u5 = 0;
                inline for (comptime comptime_property.affectedFields()) |group_fields| {
                    inline for (group_fields[1]) |field| {
                        const group = group_fields[0];
                        if (!env.decls.currentHasValue(group, comptime std.enums.nameCast(group.FieldEnum(), field), importance)) mask |= @as(u32, 1) << bit;
                        bit +%= 1;
                    }
                }
                if (mask == 0) return;
                const text = declarationValueText(ctx, declaration_index) orelse return;
                try env.decls.addPending(env.allocator, .{ .property = comptime_property, .text = text, .importance = importance, .mask = mask });
                try env.decls.addValuesOf(env.allocator, importance, comptime_property.declaredValueFromCwk(.unset), comptime isFlowRelative(comptime_property));
                if (comptime disablesNativeAppearance(comptime_property)) env.decls.noteDisablesNativeAppearance();
            },
        }
        return;
    }
    switch (property) {
        .all => {
            const cwk = parse.all(ctx, declaration_index) orelse return;
            env.decls.addAll(importance, cwk);
            env.decls.noteDisablesNativeAppearance();
        },
        inline else => |comptime_property| {
            const parse_fn = @field(parse, @tagName(comptime_property));
            const value_or_null = switch (comptime std.meta.ArgsTuple(@TypeOf(parse_fn))) {
                struct { *ValueContext, Ast.Index } => parse_fn(ctx, declaration_index),
                struct { *ValueContext, Ast.Index, *std.heap.FixedBufferAllocator } => blk: {
                    fba.reset();
                    break :blk try parse_fn(ctx, declaration_index, fba);
                },
                struct { *ValueContext, Ast.Index, *std.heap.FixedBufferAllocator, Urls.Managed } => blk: {
                    fba.reset();
                    break :blk try parse_fn(ctx, declaration_index, fba, urls);
                },
                struct { *ValueContext, Ast.Index, *Environment } => try parse_fn(ctx, declaration_index, env),
                struct { *ValueContext, Ast.Index, *Environment, Urls.Managed } => try parse_fn(ctx, declaration_index, env, urls),
                else => |T| @compileError(@typeName(T) ++ " is not a supported argument list for a property parser"),
            };

            const value = if (value_or_null) |parsed_value|
                parsed_value
            else if (parse.all(ctx, declaration_index)) |cwk|
                comptime_property.declaredValueFromCwk(cwk)
            else
                return;

            try env.decls.addValuesOf(env.allocator, importance, value, comptime isFlowRelative(comptime_property));
            if (comptime disablesNativeAppearance(comptime_property)) env.decls.noteDisablesNativeAppearance();
        },
    }
}

/// CSS Logical 1 §4: the properties whose physical mapping depends on the inline base
/// direction (horizontal-tb: inline-start is left in `ltr`, right in `rtl`). They are
/// parsed as `ltr` mappings; `Declarations.addValuesOf` keeps the `rtl` one beside.
pub fn isFlowRelative(property: Property) bool {
    return switch (property) {
        .@"padding-inline-start", .@"padding-inline-end", .@"padding-inline",
        .@"margin-inline-start", .@"margin-inline-end", .@"margin-inline",
        .@"inset-inline-start", .@"inset-inline-end", .@"inset-inline",
        .@"border-inline-start-width", .@"border-inline-start-style", .@"border-inline-start-color", .@"border-inline-start",
        .@"border-inline-end-width", .@"border-inline-end-style", .@"border-inline-end-color", .@"border-inline-end",
        .@"border-inline-width", .@"border-inline-style", .@"border-inline-color", .@"border-inline",
        .@"border-start-start-radius", .@"border-start-end-radius", .@"border-end-start-radius", .@"border-end-end-radius",
        => true,
        else => false,
    };
}

/// Whether `property` sets any of the properties that disable native appearance for
/// widgets (CSS UI 4 §7.2.1): a background property, a border color, style, width,
/// image or radius — a shorthand counts through its longhands.
fn disablesNativeAppearance(comptime property: Property) bool {
    inline for (comptime property.affectedFields()) |group_fields| {
        switch (group_fields[0]) {
            .background_color, .background_clip, .background, .border_colors, .border_styles, .border_radii => return true,
            .horizontal_edges, .vertical_edges => inline for (group_fields[1]) |field| {
                const name = @tagName(field);
                if (comptime std.mem.startsWith(u8, name, "border_")) return true;
            },
            else => {},
        }
    }
    return false;
}

test "parsing properties from a stylesheet" {
    const allocator = std.testing.allocator;
    const input =
        \\test {
        \\  all: unset;
        \\  all: initial inherit unset;
        \\
        \\  unknown: inherit;
        \\  unknown: invalid;
        \\
        \\  display: block;
        \\  display: inherit;
        \\  display: inline;
        \\  display: invalid;
        \\  position: relative;
        \\  position: neutral;
        \\  float: none;
        \\
        \\  width: 100px;
        \\  width: auto;
        \\  min-width: 7%;
        \\  max-width: none;
        \\  max-width: never;
        \\
        \\  height: 10%;
        \\  min-height: auto;
        \\  max-height: none;
        \\
        \\  padding-left: 0;
        \\  padding-right: 0px;
        \\  padding-top: -7;
        \\  padding-bottom: -7px;
        \\
        \\  border-left-width: 100px;
        \\  border-right-width: thin;
        \\  border-top-width: medium;
        \\  border-bottom-width: thick;
        \\
        \\  margin-left: auto;
        \\  margin-right: 100yards;
        \\  margin-top: 0px;
        \\  margin-bottom: 0px;
        \\
        \\  left: auto;
        \\  right: auto;
        \\  top: 100px;
        \\  bottom: unset;
        \\
        \\  background-image: url();
        \\  background-image: none;
        \\
        \\  border-left-color: #ff000000;
        \\  border-right-color: #00ff0000;
        \\  border-top-color: #0000ff00;
        \\  border-bottom-color: #000000ff;
        \\
        \\  border-left-style: dotted;
        \\  border-right-style: dashed;
        \\  border-top-style: groove;
        \\  border-bottom-style: outset;
        \\}
    ;
    const source = try SourceCode.init(input);
    var ast, const rule_list_index = blk: {
        var parser = zss.syntax.Parser.init(source, allocator);
        defer parser.deinit();
        break :blk try parser.parseCssStylesheet(allocator);
    };
    defer ast.deinit(allocator);

    var rules = rule_list_index.children(ast);
    const qualified_rule = rules.nextSkipSpaces(ast).?;
    std.debug.assert(qualified_rule.tag(ast) == .qualified_rule);
    const style_block = qualified_rule.extra(ast).index;
    std.debug.assert(style_block.tag(ast) == .style_block);
    const last_declaration = style_block.extra(ast).index;

    const ns = struct {
        fn expectEqual(
            comptime group: groups.Tag,
            decls: *const Declarations,
            block: Declarations.Block,
            expected: group.DeclaredValues(),
        ) !void {
            const Values = group.DeclaredValues();
            var values = Values{};
            decls.apply(group, block, .normal, &values);

            inline for (std.meta.fields(Values)) |field| {
                var expected_field = @field(expected, field.name);
                // `all: unset` (the block's second `all` is invalid) covers
                // every property the block does not declare.
                if (expected_field == .undeclared) expected_field = .unset;
                const actual_field = @field(values, field.name);
                actual_field.expectEqual(expected_field) catch |err| {
                    std.debug.print("field {s}.{s}\n", .{ @tagName(group), field.name });
                    return err;
                };
            }
        }
    };

    var env = zss.Environment.init(allocator, &.empty_document, .all_insensitive, .no_quirks);
    defer env.deinit();

    var urls = Urls.init(&env);
    defer urls.deinit(allocator);

    var buffer: [recommended_buffer_size]u8 = undefined;
    const block = try parseDeclarationsFromAst(&env, ast, source, &buffer, last_declaration, urls.toManaged(allocator, &env));
    urls.commit(&env);

    try ns.expectEqual(.box_style, &env.decls, block, .{
        .display = .{ .declared = .@"inline" },
        .position = .{ .declared = .relative },
        .float = .{ .declared = .none },
    });

    try ns.expectEqual(.content_width, &env.decls, block, .{
        .width = .{ .declared = .auto },
        .min_width = .{ .declared = .{ .percentage = .{ .number = 7 } } },
        .max_width = .{ .declared = .none },
    });

    try ns.expectEqual(.content_height, &env.decls, block, .{
        .height = .{ .declared = .{ .percentage = .{ .number = 10 } } },
        .min_height = .{ .declared = .auto },
        .max_height = .{ .declared = .none },
    });

    try ns.expectEqual(.horizontal_edges, &env.decls, block, .{
        // Unitless zero is a length (CSS Values 4 §6.2).
        .padding_left = .{ .declared = .{ .px = 0 } },
        .padding_right = .{ .declared = .{ .px = 0 } },
        .border_left = .{ .declared = .{ .px = 100 } },
        .border_right = .{ .declared = .thin },
        .margin_left = .{ .declared = .auto },
        .margin_right = .unset,
    });

    try ns.expectEqual(.vertical_edges, &env.decls, block, .{
        .padding_top = .unset,
        // Negative padding is invalid (CSS 2.1 §8.4).
        .padding_bottom = .unset,
        .border_top = .{ .declared = .medium },
        .border_bottom = .{ .declared = .thick },
        .margin_top = .{ .declared = .{ .px = 0 } },
        .margin_bottom = .{ .declared = .{ .px = 0 } },
    });

    try ns.expectEqual(.insets, &env.decls, block, .{
        .left = .{ .declared = .auto },
        .right = .{ .declared = .auto },
        .top = .{ .declared = .{ .px = 100 } },
        .bottom = .unset,
    });

    try ns.expectEqual(.background, &env.decls, block, .{
        .image = .{ .declared = &.{.none} },
        .repeat = .unset,
        .attachment = .unset,
        .position = .unset,
        .origin = .unset,
        .size = .unset,
    });

    try ns.expectEqual(.border_colors, &env.decls, block, .{
        .left = .{ .declared = .{ .rgba = 0xff000000 } },
        .right = .{ .declared = .{ .rgba = 0x00ff0000 } },
        .top = .{ .declared = .{ .rgba = 0x0000ff00 } },
        .bottom = .{ .declared = .{ .rgba = 0x000000ff } },
    });

    try ns.expectEqual(.border_styles, &env.decls, block, .{
        .left = .{ .declared = .dotted },
        .right = .{ .declared = .dashed },
        .top = .{ .declared = .groove },
        .bottom = .{ .declared = .outset },
    });
}
