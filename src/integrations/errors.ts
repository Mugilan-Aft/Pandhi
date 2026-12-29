export class IntegrationError extends Error {
  readonly code = "NOT_CONFIGURED" as const;

  constructor(message = "This integration is not configured.") {
    super(message);
    this.name = "IntegrationError";
  }
}
