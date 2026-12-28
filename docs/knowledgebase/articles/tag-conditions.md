Use a condition when part of your document should appear only for certain records. Always test both outcomes and an empty value.

**Before you start:** Choose the fields and relationships in [Choose information](#choose-data). For an orientation and the format checklist, open [Find the right merge tag](#merge-tags).

#### Conditionals

#### Boolean conditional

```
{#IsActive}
  Account is active.
{/IsActive}

{#IsActive}
  Active.
{:else}
  Inactive.
{/IsActive}
```

Truthy values: Boolean `true`, non-empty lists, any non-null non-false non-empty-string value.

#### Inverse conditional

Show when falsy. Opposite of `{#Field}`.

```
{^Closed__c}
  Still open.
{/Closed__c}

{^IsActive}
  Inactive.
{:else}
  Active.
{/IsActive}
```

#### IF comparison expressions

Supports `>`, `<`, `>=`, `<=`, `=` (or `==`), `!=`. Values can be field refs, quoted strings, or numbers.

```
{#IF Amount > 100000}
  Large deal — requires approval.
{/IF}

{#IF StageName = 'Closed Won'}
  Congratulations!
{:else}
  Keep pushing.
{/IF}

{#IF Priority != 'Low'}
  Escalate this case.
{/IF}
```

String comparisons are case-sensitive.

#### Match a text value exactly

Put a text value in quotes to compare it exactly. Capital letters and leading zeros count.

1. Write the value in quotes, the way it is stored: `{#IF Site = 'Depot-A'}`.
2. For an identifier with leading zeros, keep them inside the quotes: `{#IF AccountNumber = '0012'}`.
3. Generate a sample for a record whose value matches, and one whose value differs only in case or zeros.

With quotes, `depot-a` does not match `'Depot-A'`, and `12` does not match `'0012'`. A number field still compares as a number, so `{#IF Amount = '1000'}` matches 1000.00. Without quotes, a number is compared as a number: `{#IF AccountNumber = 12}` matches `0012`. A checkbox matches `true` or `false` in any case.

You are done when the matching record shows the first branch and the near-miss record shows the `{:else}` branch.

#### Compare two fields

Put a field name on both sides to compare one value with another on the same record.

```
{#IF Amount > ExpectedRevenue}
  Needs approval: the amount is above expected revenue.
{:else}
  Within expected revenue.
{/IF}

{#IF BillingCity = ShippingCity}
  Bills and ships to the same city.
{/IF}
```

1. Write the field name on the right without quotes. Use the same API name you would put in a merge tag, such as `ExpectedRevenue` or `Account.AnnualRevenue`.
2. Make sure both fields are selected in the template's data, so Portwood has both values.
3. In an HTML template, write `>` as `&gt;` and `<` as `&lt;` if your editor requires it.

How the right-hand side is read:

- A name that matches a selected field is compared as that field's value.
- A word in quotes, such as `'ExpectedRevenue'`, is always compared as text.
- A word that is not a selected field, such as `Prospecting` in `{#IF StageName = Prospecting}`, is compared as text, as before.
- If either field is blank, `>`, `<`, `>=` and `<=` are false. `=` is true only when both are blank, and `!=` is true when one has a value.

You are done when a record where the first field is bigger shows the first branch, a record where both fields are equal shows the `=` branch, and a record with one field blank shows the `{:else}` branch for `>`.

#### AND / OR / NOT

Combine comparisons with boolean operators. Both word-form (`AND`, `OR`, `NOT` — case-insensitive) and symbolic form (`&&`, `||`, `!`) work. Parentheses control precedence.

```
{#IF Amount > 100000 AND Stage = 'Negotiation/Review'}
  Large deal in negotiation — escalate.
{/IF}

{#IF Stage = 'Closed Won' OR Stage = 'Closed - Pending Funding'}
  Pipeline closed.
{/IF}

{#IF NOT IsPrivate__c}
  Public record.
{/IF}
```

Default precedence (highest first): `NOT` → comparisons → `AND` → `OR`. Use parens to override:

```
{#IF (Amount > 100000 OR Strategic__c) AND IsClosed = false}
  Large or strategic, still open.
{/IF}
```

Arbitrarily long chains and grouping work:

```
{#IF (Region = 'NA') OR (Region = 'EU' AND Tier__c = 'Gold') OR (Strategic__c)}
  Eligible for premium support.
{/IF}
```

Quoted strings are opaque — `AND` / `OR` inside quotes is treated as part of the string, not as an operator.

#### Nested IF blocks

`{#IF}…{/IF}` blocks can be nested arbitrarily deep. Common pattern: an outer IF gates a whole section, inner IFs gate sub-sections within it.

```
{#IF Work_Tasks__r.totalSize != 0}
  WORK TASKS
  …table with Work Tasks loop…
  {#IF Work_Task_Step_Count__c != 0}
    …Steps table with Steps loop…
  {/IF}
{/IF}
```

`Rel.totalSize` returns 0 (not null) when the child relationship is empty, so `{#IF Rel.totalSize != 0}` is the canonical "render this section if there are rows" check.
