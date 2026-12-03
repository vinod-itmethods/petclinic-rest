package org.springframework.samples.petclinic.repository.jpa;

import jakarta.persistence.EntityManager;
import org.junit.jupiter.api.Test;
import org.springframework.samples.petclinic.model.BaseEntity;
import org.springframework.samples.petclinic.model.Owner;
import org.springframework.samples.petclinic.model.Pet;
import org.springframework.samples.petclinic.model.PetType;
import org.springframework.samples.petclinic.model.Specialty;
import org.springframework.samples.petclinic.model.User;
import org.springframework.samples.petclinic.model.Vet;
import org.springframework.samples.petclinic.model.Visit;
import org.springframework.test.util.ReflectionTestUtils;

import java.util.function.Consumer;

import static org.assertj.core.api.Assertions.assertThat;
import static org.mockito.Mockito.mock;
import static org.mockito.Mockito.verify;
import static org.mockito.Mockito.when;

class JpaRepositorySaveTests {

    @Test
    void shouldCopyManagedOwnerId() {
        JpaOwnerRepositoryImpl repository = new JpaOwnerRepositoryImpl();
        assertManagedIdCopied(new Owner(), new Owner(), repository, repository::save);
    }

    @Test
    void shouldCopyManagedPetId() {
        JpaPetRepositoryImpl repository = new JpaPetRepositoryImpl();
        assertManagedIdCopied(new Pet(), new Pet(), repository, repository::save);
    }

    @Test
    void shouldCopyManagedPetTypeId() {
        JpaPetTypeRepositoryImpl repository = new JpaPetTypeRepositoryImpl();
        assertManagedIdCopied(new PetType(), new PetType(), repository, repository::save);
    }

    @Test
    void shouldCopyManagedSpecialtyId() {
        JpaSpecialtyRepositoryImpl repository = new JpaSpecialtyRepositoryImpl();
        assertManagedIdCopied(new Specialty(), new Specialty(), repository, repository::save);
    }

    @Test
    void shouldCopyManagedVetId() {
        JpaVetRepositoryImpl repository = new JpaVetRepositoryImpl();
        assertManagedIdCopied(new Vet(), new Vet(), repository, repository::save);
    }

    @Test
    void shouldCopyManagedVisitId() {
        JpaVisitRepositoryImpl repository = new JpaVisitRepositoryImpl();
        assertManagedIdCopied(new Visit(), new Visit(), repository, repository::save);
    }

    @Test
    void shouldCopyManagedUsername() {
        EntityManager entityManager = mock(EntityManager.class);
        JpaUserRepositoryImpl repository = new JpaUserRepositoryImpl();
        ReflectionTestUtils.setField(repository, "em", entityManager);
        User detached = new User();
        detached.setUsername("detached");
        User managed = new User();
        managed.setUsername("managed");
        when(entityManager.find(User.class, detached.getUsername())).thenReturn(managed);
        when(entityManager.merge(detached)).thenReturn(managed);

        repository.save(detached);

        assertThat(detached.getUsername()).isEqualTo(managed.getUsername());
        verify(entityManager).merge(detached);
    }

    private <T extends BaseEntity> void assertManagedIdCopied(
        T detached, T managed, Object repository, Consumer<T> save) {
        EntityManager entityManager = mock(EntityManager.class);
        ReflectionTestUtils.setField(repository, "em", entityManager);
        detached.setId(1);
        managed.setId(2);
        when(entityManager.merge(detached)).thenReturn(managed);

        save.accept(detached);

        assertThat(detached.getId()).isEqualTo(managed.getId());
        verify(entityManager).merge(detached);
    }
}
