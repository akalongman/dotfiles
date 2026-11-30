---
name: rules-php
description: Apply PHP coding standards for any task that creates, edits, reviews, refactors, or formats PHP code;
paths:
  - "**/*.php"
  - "**/composer.json"
  - "**/composer.lock"
  - "**/phpunit.xml"
---

# Laravel & PHP Guidelines for AI Code Assistants

## Core Laravel Principle

**Follow Laravel conventions first.** If Laravel has a documented way to do something, use it. Only deviate when you have a clear justification.

**Prefer the framework's implementation over the native PHP equivalent.** When Laravel (or the active framework) ships a helper, facade, or class that covers what a native PHP function does, reach for that instead of the raw function.

```php
// Prefer
Str::lower($value);      // over strtolower($value)
Str::upper($value);      // over strtoupper($value)
Str::contains($h, $n);   // over str_contains($h, $n)
Arr::get($data, 'a.b');  // over nested isset() / null coalescing
now();                   // over Carbon::now()
Http::get($url);         // over curl_* / file_get_contents
Storage::get($path);     // over file_get_contents on a local path
```

Why it is the default, not dogma: the framework versions are usually multibyte-safe (`Str::lower` wraps `mb_strtolower`), fluent and chainable, macroable, and mockable in tests, and they keep a codebase reading in one idiom. Still apply judgment. If the native call is genuinely simpler and the helper adds nothing (a plain `count()`, `array_map` on a real array), do not wrap it just to wrap it. The rule is "prefer the framework tool when it exists and adds value," not "never call a native function."

## PHP Standards

- Follow PSR-1, PSR-2, and PSR-12
- Use camelCase for non-public-facing strings
- Use short nullable notation: `?string` not `string|null`
- Always specify `void` return types when methods return nothing
- Post-increment operator should be used only as single instruction
- Closure not using "$this" should be declared static
- PHP internal functions must be imported
- All PHP files must declare declare(strict_types=1) at the top

## Class Structure
- Use typed properties, not docblocks
- Constructor property promotion when all properties can be promoted
- One trait per line
- Put methods by visibility from top to bottom: public methods, protected methods and private methods

## Type Declarations & Docblocks
- Document iterables with generics:
  ```php
  /** @return Collection<int, User> */
  public function getUsers(): Collection
  ```

### Docblock Rules
- Don't use docblocks for fully type-hinted methods (unless description needed)
- **Always use fully qualified names in docblocks**, unless the project's formatter imports them. Pint's Laravel preset, the default when a project has no `pint.json`, runs `fully_qualified_strict_types`, which turns the FQCNs in `@param`, `@return`, `@property`, `@var`, `@throws`, `@mixin` and `@phpstan-use` tags into an import plus the short name and leaves `@method` lines fully qualified; in such a project write those tags with the short name and its import, keep `@method` lines fully qualified, and let the formatter's output stand (2026-11-11, probed tag by tag on Pint 1.30.5).
  ```php
  /** @return \Longman\Url\Url */
  ```
- Use one-line docblocks when possible: `/** @var string */`
- Add inline `/** @var \FQCN $variable */` annotations for variable assignments where the IDE / static analysis cannot infer the concrete type. Common triggers: `Collection::first()` / `firstOrFail()` returning generic `mixed`, factory `create()` / `make()` returning the base `Model` class, `app(Contract::class)` container resolutions, partial Mockery mocks. Place the annotation as a one-line block on its own line, immediately above the assignment, using a fully-qualified class name (the imported short name where the formatter imports docblock names, as above). Skip the annotation when the right-hand side is already typed (method return-type declared, constructor `new ConcreteClass()`, fully-typed factory call).
  ```php
  // Add: return type is generic mixed
  /** @var \App\Models\Courses\Course $course */
  $course = FakeDataProvider::createRandomCourses()->first();

  // Skip: service method's return type already declares Course
  $course = $this->coursesService->findOneByIdOrFail($scope, $id);

  // Skip: constructor literal is unambiguous
  $resource = new CourseEquivalencyResource($model);
  ```
- Most common type should be first in multi-type docblocks:
  ```php
  /** @var \Illuminate\Support\Collection|\SomeWeirdVendor\Collection */
  ```
- If one parameter needs docblock, add docblocks for all parameters
- For iterables, always specify key and value types:
  ```php
  /**
   * @param array<int, MyObject> $myArray
   * @param int $typedArgument
   */
  function someFunction(array $myArray, int $typedArgument) {}
  ```
- Use array shape notation for fixed keys, put each key on it's own line:
  ```php
  /** @return array{
     first: SomeClass,
     second: SomeClass
  } */
  ```

## Control Flow
- **Happy path last**: Handle error conditions first, success case last
- **Avoid else**: Use early returns instead of nested conditions
- **Separate conditions**: Prefer multiple if statements over compound conditions
- **Always use curly brackets** even for single statements
- **Ternary operators**: Each part on own line unless very short

```php
// Happy path last
if (! $user) {
    return null;
}

if (! $user->isActive()) {
    return null;
}

// Process active user...

// Short ternary
$name = $isFoo ? 'foo' : 'bar';

// Multi-line ternary
$result = $object instanceof Model
    ? $object->name
    : 'A default value';

// Ternary instead of else
$condition
    ? $this->doSomething()
    : $this->doSomethingElse();
```

## Pipe Operator (PHP 8.5+)

When the project's PHP floor is 8.5 or higher, prefer the pipe operator over nested unary function calls, pairing it with first-class callable syntax so no wrapper closures are needed. The pipe passes exactly one value, so a multi-argument step should stay an ordinary call (often the terminal one) rather than being forced into the pipeline behind a closure.

```php
// Avoid: inside-out nesting
return static::applyRelationTree(
    static::$structure,
    static::normalizeRelations(array_merge($alwaysOn, $relations)),
);

// Prefer: the unary chain flattens; the binary terminal call stays ordinary
$tree = array_merge($alwaysOn, $relations)
    |> static::normalizeRelations(...);

return static::applyRelationTree(static::$structure, $tree);
```

## Laravel Conventions

### Routes
- URLs: kebab-case (`/open-source`)
- Route names: camelCase (`->name('openSource')`)
- Parameters: camelCase (`{userId}`)
- Use tuple notation: `[Controller::class, 'method']`

### Controllers
- Plural resource names (`PostsController`)
- Stick to CRUD methods (`index`, `create`, `save`, `show`, `edit`, `update`, `destroy`)
- Extract new controllers for non-CRUD actions

### Configuration
- Files: kebab-case (`pdf-generator.php`)
- Keys: snake_case (`chrome_path`)
- Add service configs to `config/services.php`, don't create new files
- Use `config()` helper, avoid `env()` outside config files

### Artisan Commands
- Names: kebab-case (`delete-old-records`)
- Always provide feedback (`$this->comment('All ok!')`)
- Show progress for loops, summary at end
- Put output BEFORE processing item (easier debugging):
  ```php
  $items->each(function (Item $item) {
      $this->info('Processing item id `' . $item->id . '`...');
      $this->processItem($item);
  });

  $this->comment('Processed ' . $items->count() . ' items.');
  ```

## Strings & Formatting

- **String concatenation** use concatenation over interpolation
- **String quotes** use single quotes where possible
- **Case functions on user input** before choosing one, probe it on every script the product accepts: `mb_strtoupper`/`Str::upper` turns Georgian Mkhedruli into Mtavruli, while `strtoupper` is ASCII-only and leaves Cyrillic unfolded (2026-11-11, a code-uniqueness fix stopped folding Cyrillic)

## Enums

- Use PascalCase for enum values

## Comments

- Never add comments to tests that restate what the test does - the test name should carry that. A non-obvious *why* the name cannot express (for example, why a specific fixture value is pinned) is still allowed.

## Whitespace

- Add blank lines between statements for readability
- Exception: sequences of equivalent single-line operations
- No extra empty lines between `{}` brackets
- Let code "breathe" - avoid cramped formatting

## Validation

- Use array notation for multiple rules (easier for custom rule classes):
  ```php
  public function rules() {
      return [
          'email' => ['required', 'email'],
      ];
  }
  ```
- Custom validation rules use snake_case:
  ```php
  Validator::extend('organisation_type', function ($attribute, $value) {
      return OrganisationType::isValid($value);
  });
  ```

## Blade Templates

- Indent with 4 spaces
- No spaces after control structures:
  ```blade
  @if($condition)
      Something
  @endif
  ```

## Authorization

- Policies use camelCase: `Gate::define('editPost', ...)`
- Use CRUD words, but `view` instead of `show`
- Rely on Laravel's automatic policy discovery. Do NOT register policies in `AuthServiceProvider::$policies` (or `Gate::policy(...)`) when the policy follows the naming convention: `App\Models\...\Foo` resolves to `App\Policies\...\FooPolicy`, mirroring the sub-namespace after `Models\`. The `$policies` array should stay empty. Add an explicit mapping ONLY when a policy's name or namespace deviates from that convention.

## Translations

- Use `__()` function over `@lang`:

## API Routing

- Use plural resource names: `/errors`
- Use kebab-case: `/error-occurrences`
- You can use deep nesting:
  ```
  /errors/1/occurrences/2/records
  ```

## Testing

- Before citing a test as the proof that a protection holds (in a review reply, a
  rebuttal, a commit message, or a spec), mutation-check it: remove or invert the
  protection, run the test, confirm it fails, then restore. A test that still passes
  locks nothing, and citing it publishes a false guarantee. The two usual causes:
  - The fixture already produces the asserted result without the protection, for
    example rows inserted in the order an `ORDER BY` should impose, so the test passes
    with the ordering deleted. Arrange fixtures so the unprotected code gives the
    wrong answer (insert the row that must lose first).
  - The test hooks the mechanism it is testing, for example forcing a race from the
    write path's `saving` event, so it goes silent the moment that write takes
    another form. Hook an earlier, implementation-independent point (the read that
    loaded the row, through a one-shot `retrieved` listener), and assert the hook
    actually fired so the test cannot pass vacuously.
- When mutation-checking, snapshot the file before mutating and restore from that
  copy (comparing its checksum), never with `git checkout`: the file under a check
  usually holds uncommitted work, and checkout restores HEAD, silently discarding it.

## Quick Reference

### File Structure
- Controllers: plural resource name + `Controller` (`PostsController`)
- Views: camelCase (`openSource.blade.php`)
- Jobs: action-based (`CreateUser`, `SendEmailNotification`)
- Events: tense-based (`UserRegistering`, `UserRegistered`)
- Listeners: action + `Listener` suffix (`SendInvitationMailListener`)
- Requests: action + `Request` suffix (`SaveUserRequest`)
- Commands: action + `Command` suffix (`PublishScheduledPostsCommand`)
- Mailables: purpose + `Mail` suffix (`AccountActivatedMail`)
- Resources/Transformers: plural + `Resource`/`Transformer` (`UsersResource`)
- Enums: descriptive name, no prefix (`OrderStatus`, `BookingType`)

### Composer Dependencies

- When adopting an API introduced mid-major in a dependency (e.g. a method added in PHPUnit 13.2 while the constraint says `^13.0`), raise the composer constraint floor to that minor in the same change. The locked version is not the contract; the constraint is. CI runs or fresh installs that resolve an older minor will fail on the missing API even though it works locally.
