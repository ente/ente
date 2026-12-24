import BookProgressContent from "./BookProgressContent";
import { BookIcon, SuccessIcon, UploadIcon } from "./icons";

export type CheckoutProgress =
    | { stage: "preparing" | "uploading"; percent: number }
    | { stage: "opening" };

const preparationShare = 42;

const stages = {
    preparing: {
        Icon: BookIcon,
        title: "Preparing your book",
        description:
            "We’re putting your photos and pages together for print. The upload will start automatically.",
    },
    uploading: {
        Icon: UploadIcon,
        title: "Uploading your book",
        description:
            "Keep this tab open. Checkout will open automatically when the upload finishes.",
    },
    opening: {
        Icon: SuccessIcon,
        title: "Opening checkout",
        description:
            "Your photobook is ready. We’ll take you to the checkout page in a moment.",
    },
};

export default function CheckoutProgressContent({
    progress,
}: {
    progress: CheckoutProgress;
}) {
    const { Icon, title, description } = stages[progress.stage];
    let percent = 100;
    if (progress.stage === "preparing") {
        percent = Math.round((preparationShare * progress.percent) / 100);
    } else if (progress.stage === "uploading") {
        percent =
            preparationShare +
            Math.round(((100 - preparationShare) * progress.percent) / 100);
    }

    return (
        <BookProgressContent
            id="checkout-progress"
            Icon={Icon}
            title={title}
            description={description}
            percent={percent}
            progressLabel="Book preparation and upload"
        />
    );
}
