import { PageLoader } from "@/components/staff/page-loader";

/** Route changes keep the rail and top bar; only the page body waits. */
export default function Loading() {
  return <PageLoader variant="content" />;
}
