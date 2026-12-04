import { Slide } from "@mui/material";
import type { TransitionProps } from "@mui/material/transitions";
import React from "react";

export const LockerSlideFromRight = React.forwardRef<
    unknown,
    TransitionProps & { children: React.ReactElement }
>((props, ref) => <Slide direction="left" ref={ref} {...props} />);
